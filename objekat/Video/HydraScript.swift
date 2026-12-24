import Foundation
import JavaScriptCore
import Metal

// MARK: - A Hydra code, read and compiled
//
// Hydra is JavaScript that writes GLSL: `osc(10).kaleid(5).out()` builds ONE fragment shader, and whatever
// moves (a function, an array, a slider) is a uniform whose value is asked for at every frame. Hydra's own
// compiler does that part, in JavaScriptCore (@see Resources/hydra.js); the GLSL it writes is close enough to
// Metal's language to be compiled as it is, behind a small header (`HydraShader`).
//
//   HydraScript   one JavaScript world with one code in it: gives the shaders, then the uniforms of a frame.
//   HydraProgram  what a code compiles to, shared by every card that holds the same code.
//   HydraLibrary  the programs already compiled.
//
// The JavaScript world has no file, no network, no page and no timer: nothing is put in it but hydra.js.

/// Why a code cannot be drawn, and where.
nonisolated struct HydraError: Error, Equatable, Sendable {
    var message: String
    /// Line of the user's code, from 1. nil when the mistake has no place (a shader that does not compile).
    var line: Int?
    /// The usual mistakes, which the interface says in its own language (@see HydraError.shown).
    enum Reason: String, Sendable { case noOutput, tooLong, sliderName, sliderNumbers, unavailable, unknown, shader }
    var reason: Reason? = nil
    /// The word at fault.
    var name: String? = nil
}

/// One JavaScript world holding one code. One thread at a time (its owner's lock).
nonisolated final class HydraScript: @unchecked Sendable {

    struct Pass: Decodable, Sendable {
        var output: Int
        var frag: String
        /// [name, type], in the order `Frame.Pass.values` answers in.
        var uniforms: [[String]]
        /// The textures read (`o0`…`o3`, `s0`…`s3`).
        var textures: [String]
    }

    struct Description: Decodable, Sendable {
        var shown: Int
        var sliders: [VideoHydra.Slider]
        var passes: [Pass]
    }

    struct Request: Encodable {
        var time: Double
        var bpm: Double
        var step: Int
        var width: Int
        var height: Int
        var sliders: [String: Double]
    }

    struct Frame: Decodable {
        enum Value: Decodable {
            case number(Double), texture(String)
            init(from d: Decoder) throws {
                let c = try d.singleValueContainer()
                if let n = try? c.decode(Double.self) { self = .number(n) } else { self = .texture(try c.decode(String.self)) }
            }
        }
        struct Pass: Decodable { var output: Int; var values: [Value] }
        var time: Double
        var passes: [Pass]
    }

    let description: Description
    private let context: JSContext
    private let frameFunction: JSValue

    /// hydra.js. The tools that run outside the app name the file themselves.
    nonisolated(unsafe) static var compilerURL = Bundle.main.url(forResource: "hydra", withExtension: "js")
    private static let compiler: String? = compilerURL.flatMap { try? String(contentsOf: $0, encoding: .utf8) }

    private static let userFile = "code.hydra"
    /// A code that has not answered after this long is stopped.
    private static let timeLimit = 1.0

    /// `trial`: evaluates one frame, to find every slider and mistake (@see hydra.js, `describe`).
    init(_ code: String, trial: Bool) throws {
        guard let compiler = Self.compiler, let c = JSContext(virtualMachine: JSVirtualMachine()) else {
            throw HydraError(message: "Hydra's compiler is missing", line: nil)
        }
        context = c
        c.exceptionHandler = { ctx, e in ctx?.exception = e }
        c.evaluateScript(compiler, withSourceURL: URL(string: "hydra.js"))
        try Self.check(c)
        Self.limit(c)
        guard let host = c.objectForKeyedSubscript("__objekat"), host.isObject,
              let frame = host.objectForKeyedSubscript("frame") else {
            throw HydraError(message: "Hydra's compiler is broken", line: nil)
        }
        frameFunction = frame
        // Out of the code's reach.
        c.evaluateScript("delete globalThis.__objekat")
        host.invokeMethod("begin", withArguments: [])
        c.evaluateScript(code, withSourceURL: URL(string: Self.userFile))
        try Self.check(c)
        let text = host.invokeMethod("describe", withArguments: [trial])?.toString() ?? ""
        try Self.check(c)
        description = try JSONDecoder().decode(Description.self, from: Data(text.utf8))
    }

    func frame(_ r: Request) throws -> Frame {
        let json = String(decoding: try JSONEncoder().encode(r), as: UTF8.self)
        let text = frameFunction.call(withArguments: [json])?.toString() ?? ""
        try Self.check(context)
        return try JSONDecoder().decode(Frame.self, from: Data(text.utf8))
    }

    /// Throws what the last call raised, with the line of the USER's code it came through.
    private static func check(_ c: JSContext) throws {
        guard let e = c.exception else { return }
        c.exception = nil
        var line: Int?
        if e.isObject {
            // The first place of the call stack that lies in the user's code; a syntax mistake has no stack
            // there, only its own line.
            let stack = e.objectForKeyedSubscript("stack")?.toString() ?? ""
            if let r = stack.range(of: userFile + ":") {
                line = Int(stack[r.upperBound...].prefix { $0.isNumber })
            } else if e.objectForKeyedSubscript("sourceURL")?.toString()?.hasSuffix(userFile) == true {
                line = e.objectForKeyedSubscript("line").map { Int($0.toInt32()) }
            }
        }
        let message = e.toString() ?? "unknown error"
        var error = HydraError(message: message, line: line)
        if e.isObject, let own = e.objectForKeyedSubscript("objekat"), own.isObject {
            error.reason = own.atIndex(0)?.toString().flatMap(HydraError.Reason.init)
            error.name = own.atIndex(1)?.toString()
        } else if let r = message.range(of: #"(?<=Can't find variable: )[\w$]+|[\w$]+(?= is not a function)"#, options: .regularExpression) {
            error.reason = .unknown
            error.name = String(message[r])
        } else if message.contains("terminated") {
            error.reason = .tooLong
        }
        throw error
    }

    /// Stops a code that never ends. The function is JavaScriptCore's own but is not in its public headers:
    /// looked up by name, so that a macOS without it only loses this protection.
    private static func limit(_ c: JSContext) {
        typealias Callback = @convention(c) (JSContextRef?, UnsafeMutableRawPointer?) -> Bool
        typealias SetLimit = @convention(c) (JSContextGroupRef?, Double, Callback?, UnsafeMutableRawPointer?) -> Void
        guard let p = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "JSContextGroupSetExecutionTimeLimit") else { return }
        unsafeBitCast(p, to: SetLimit.self)(JSContextGetGroup(c.jsGlobalContextRef), timeLimit, { _, _ in true }, nil)
    }
}

// MARK: - From Hydra's GLSL to Metal

nonisolated enum HydraShader {

    /// Hydra's fragment shader as Metal's. The GLSL becomes the body of a struct, so that its functions read
    /// the uniforms as they do in GLSL; the fragment fills them, runs `main`, and returns the colour.
    /// Buffer 0: time, width, height, then the numbers. Textures: those read, in order.
    static func metal(_ pass: HydraScript.Pass) -> String {
        var body = pass.frag.components(separatedBy: "\n")
            .filter { l in
                let t = l.trimmingCharacters(in: .whitespaces)
                return !t.hasPrefix("precision ") && !t.hasPrefix("varying ") && !t.hasPrefix("uniform ")
            }.joined(separator: "\n")
        body = body.replacingOccurrences(of: #"\bvoid\s+main\s*\(\s*\)"#, with: "void run()", options: .regularExpression)
        var members = "", parameters = "", fills = "", numbers = 3, textures = 0
        for u in pass.uniforms {
            if u[1] == "sampler2D" {
                members += "sampler2D \(u[0]);\n"
                parameters += ", texture2d<float> t\(textures) [[texture(\(textures))]]"
                fills += "h.\(u[0]).t = t\(textures);\n"
                textures += 1
            } else {
                members += "float \(u[0]);\n"
                fills += "h.\(u[0]) = u[\(numbers)];\n"
                numbers += 1
            }
        }
        return """
        #include <metal_stdlib>
        using namespace metal;
        typedef float2 vec2; typedef float3 vec3; typedef float4 vec4;
        typedef int2 ivec2; typedef int3 ivec3; typedef int4 ivec4;
        typedef float2x2 mat2; typedef float3x3 mat3; typedef float4x4 mat4;
        // Hydra's outputs are read without smoothing, and their edges held.
        constexpr sampler nearestPixel(coord::normalized, address::clamp_to_edge, filter::nearest);
        struct sampler2D { texture2d<float> t; };
        static float4 texture2D(sampler2D s, float2 p) { return s.t.sample(nearestPixel, p); }
        static float mod(float a, float b) { return a - b * floor(a / b); }
        template <typename T> T mod(T a, float b) { return a - b * floor(a / b); }
        template <typename T> T mod(T a, T b) { return a - b * floor(a / b); }
        static float atan(float a, float b) { return atan2(a, b); }
        struct Shader {
        float time; vec2 resolution, uv; vec4 gl_FragCoord, gl_FragColor;
        \(members)
        \(body)
        };
        vertex float4 hydraCanvas(uint i [[vertex_id]]) {
            return float4(i == 1 ? 3.0 : -1.0, i == 2 ? 3.0 : -1.0, 0, 1);
        }
        fragment float4 hydra(float4 position [[position]], constant float *u [[buffer(0)]]\(parameters)) {
            Shader h;
            h.time = u[0]; h.resolution = float2(u[1], u[2]);
            h.gl_FragCoord = float4(position.xy, 0, 1);
            h.uv = h.gl_FragCoord.xy / h.resolution;
            h.gl_FragColor = 0;
            \(fills)
            h.run();
            return h.gl_FragColor;
        }
        """
    }
}

// MARK: - What a code compiles to

/// Shared by every card holding the same code; what changes from one card to the next is in `HydraInstance`.
nonisolated final class HydraProgram: @unchecked Sendable {
    let code: String
    let sliders: [VideoHydra.Slider]
    /// Which of o0…o3 is shown.
    let shown: Int
    /// By output: its pipeline and, for each uniform, whether it is a texture.
    let pipelines: [Int: MTLRenderPipelineState]
    /// The picture shown comes from the entering one (`s0`), directly or through another output: the card is
    /// an effect. Otherwise it is a source, laid over the entering picture.
    let readsInput: Bool

    init(_ code: String, device: MTLDevice) throws {
        self.code = code
        let d = try HydraScript(code, trial: true).description
        guard d.passes.contains(where: { $0.output == d.shown }) else {
            throw HydraError(message: "nothing is shown: end the code with .out()", line: nil, reason: .noOutput)
        }
        sliders = d.sliders
        shown = d.shown
        var made: [Int: MTLRenderPipelineState] = [:]
        for p in d.passes { made[p.output] = try Self.pipeline(HydraShader.metal(p), device) }
        pipelines = made
        var seen: Set<String> = [], open = ["o\(d.shown)"]
        while let t = open.popLast() {
            guard seen.insert(t).inserted, t.hasPrefix("o") else { continue }
            open += d.passes.first { "o\($0.output)" == t }?.textures ?? []
        }
        readsInput = seen.contains("s0")
    }

    private static func pipeline(_ source: String, _ device: MTLDevice) throws -> MTLRenderPipelineState {
        let options = MTLCompileOptions()
        // As a browser compiles it: `voronoi` draws its chance from the sine of large numbers.
        options.fastMathEnabled = true
        do {
            let library = try device.makeLibrary(source: source, options: options)
            let d = MTLRenderPipelineDescriptor()
            d.vertexFunction = library.makeFunction(name: "hydraCanvas")
            d.fragmentFunction = library.makeFunction(name: "hydra")
            d.colorAttachments[0].pixelFormat = HydraInstance.format
            return try device.makeRenderPipelineState(descriptor: d)
        } catch {
            // Metal lists everything; the first error is the one to read.
            let text = error.localizedDescription
            let first = text.components(separatedBy: "\n").first { $0.contains("error:") } ?? text
            throw HydraError(message: "the shader does not compile: "
                             + (first.components(separatedBy: "error:").last ?? first).trimmingCharacters(in: .whitespaces), line: nil, reason: .shader)
        }
    }
}

/// The programs compiled so far, failures included: the same text always gives the same answer.
nonisolated final class HydraLibrary: @unchecked Sendable {
    static let shared = HydraLibrary()

    private let lock = NSLock()
    private var known: [String: Result<HydraProgram, HydraError>] = [:]
    private var pending: Set<String> = []
    private var revisionCount: UInt64 = 0
    private let device = MTLCreateSystemDefaultDevice()

    /// Bumped when a program asked for with `ready(_:)` arrives: what is shown must be drawn again.
    var revision: UInt64 { lock.lock(); defer { lock.unlock() }; return revisionCount }

    /// Compiles if need be (0.1 to 0.2 s): never on the display's thread.
    func program(_ code: String) -> Result<HydraProgram, HydraError> {
        lock.lock()
        if let k = known[code] { lock.unlock(); return k }
        lock.unlock()
        let r: Result<HydraProgram, HydraError>
        if let device {
            do { r = .success(try HydraProgram(code, device: device)) }
            catch let e as HydraError { r = .failure(e) }
            catch { r = .failure(HydraError(message: error.localizedDescription, line: nil)) }
        } else {
            r = .failure(HydraError(message: "no Metal device", line: nil))
        }
        lock.lock(); defer { lock.unlock() }
        // Another thread may have been quicker: one program per code.
        if let k = known[code] { return k }
        if known.count > 200 { known.removeAll() }
        known[code] = r
        return r
    }

    /// The program if it is there, asked for apart otherwise. nil = not yet, or a code that does not work.
    func ready(_ code: String) -> HydraProgram? {
        lock.lock(); defer { lock.unlock() }
        if let k = known[code] { return try? k.get() }
        guard pending.insert(code).inserted else { return nil }
        DispatchQueue.global(qos: .userInitiated).async { [self] in
            _ = program(code)
            lock.lock(); pending.remove(code); revisionCount &+= 1; lock.unlock()
        }
        return nil
    }
}
