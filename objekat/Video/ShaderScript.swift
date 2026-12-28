import Foundation
import JavaScriptCore
import Metal

// MARK: - A code, read and compiled
//
// A language (@see ShaderLanguage) is JavaScript that writes GLSL: in Hydra's, `osc(10).kaleid(5).out()` builds ONE
// fragment shader, and whatever moves (a function, an array, a slider) is a uniform whose value is asked for at every
// frame. The GLSL it writes is close enough to Metal's language to be compiled as it is, behind a small header
// (`ShaderMetal`).
//
//   ShaderScript   one JavaScript world with one code in it: gives the shaders, then the uniforms of a frame.
//   ShaderProgram  what a code compiles to, shared by every card that holds the same code.
//   ShaderLibrary  the programs already compiled.
//
// The JavaScript world has no file, no network, no page and no timer: nothing is put in it but the compiler.

/// Why a code cannot be drawn, and where.
nonisolated struct ShaderError: Error, Equatable, Sendable {
    var message: String
    /// Line of the user's code, from 1. nil when the mistake has no place (a shader that does not compile).
    var line: Int?
    /// The usual mistakes, which the interface says in its own language (@see ShaderError.shown).
    enum Reason: String, Sendable { case noOutput, tooLong, sliderName, sliderNumbers, unavailable, unknown, shader, absent }
    var reason: Reason? = nil
    /// The word at fault.
    var name: String? = nil
}

/// One JavaScript world holding one code. One thread at a time (its owner's lock).
nonisolated final class ShaderScript: @unchecked Sendable {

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
        var sliders: [VideoShader.Slider]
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

    private static let userFile = "code.shader"
    /// A code that has not answered after this long is stopped.
    private static let timeLimit = 1.0

    /// A new world with a compiler in it, and the object that compiler leaves, out of the reach of what runs next.
    static func world(_ compiler: String) throws -> (JSContext, JSValue) {
        guard let c = JSContext(virtualMachine: JSVirtualMachine()) else {
            throw ShaderError(message: "no JavaScript", line: nil)
        }
        c.exceptionHandler = { ctx, e in ctx?.exception = e }
        c.evaluateScript(compiler, withSourceURL: URL(string: "compiler.js"))
        try check(c)
        limit(c)
        guard let host = c.objectForKeyedSubscript("__objekat"), host.isObject,
              ["begin", "describe", "frame"].allSatisfy(host.hasProperty) else {
            throw ShaderError(message: "the compiler gives no __objekat { begin, describe, frame }", line: nil)
        }
        c.evaluateScript("delete globalThis.__objekat")
        return (c, host)
    }

    /// `trial`: evaluates one frame, to find every slider and mistake.
    init(_ code: String, _ language: ShaderLanguage, trial: Bool) throws {
        let (c, host) = try Self.world(language.compiler)
        context = c
        frameFunction = host.objectForKeyedSubscript("frame")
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
        var error = ShaderError(message: message, line: line)
        if e.isObject, let own = e.objectForKeyedSubscript("objekat"), own.isObject {
            error.reason = own.atIndex(0)?.toString().flatMap(ShaderError.Reason.init)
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

// MARK: - From GLSL to Metal

nonisolated enum ShaderMetal {

    /// A fragment shader as Metal's. The GLSL becomes the body of a struct, so that its functions read
    /// the uniforms as they do in GLSL; the fragment fills them, runs `main`, and returns the colour.
    /// Buffer 0: time, width, height, then the numbers. Textures: those read, in order.
    static func metal(_ pass: ShaderScript.Pass) -> String {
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
        // The outputs are read without smoothing, and their edges held.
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
        vertex float4 shaderCanvas(uint i [[vertex_id]]) {
            return float4(i == 1 ? 3.0 : -1.0, i == 2 ? 3.0 : -1.0, 0, 1);
        }
        fragment float4 shaderPicture(float4 position [[position]], constant float *u [[buffer(0)]]\(parameters)) {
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

/// Shared by every card holding the same code; what changes from one card to the next is in `ShaderInstance`.
nonisolated final class ShaderProgram: @unchecked Sendable {
    let code: String
    let language: ShaderLanguage
    let sliders: [VideoShader.Slider]
    /// Which of o0…o3 is shown.
    let shown: Int
    /// By output: its pipeline and, for each uniform, whether it is a texture.
    let pipelines: [Int: MTLRenderPipelineState]
    /// The picture shown comes from the entering one (`s0`), directly or through another output: the card is
    /// an effect. Otherwise it is a source, laid over the entering picture.
    let readsInput: Bool

    init(_ code: String, _ language: ShaderLanguage, device: MTLDevice) throws {
        self.code = code; self.language = language
        let d = try ShaderScript(code, language, trial: true).description
        guard d.passes.contains(where: { $0.output == d.shown }) else {
            throw ShaderError(message: language.catalogue.errors?["noOutput"]?.shown(in: "en") ?? "nothing is shown", line: nil,
                              reason: .noOutput)
        }
        sliders = d.sliders
        shown = d.shown
        var made: [Int: MTLRenderPipelineState] = [:]
        for p in d.passes { made[p.output] = try Self.pipeline(ShaderMetal.metal(p), device) }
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
            d.vertexFunction = library.makeFunction(name: "shaderCanvas")
            d.fragmentFunction = library.makeFunction(name: "shaderPicture")
            d.colorAttachments[0].pixelFormat = ShaderInstance.format
            return try device.makeRenderPipelineState(descriptor: d)
        } catch {
            // Metal lists everything; the first error is the one to read.
            let text = error.localizedDescription
            let first = text.components(separatedBy: "\n").first { $0.contains("error:") } ?? text
            throw ShaderError(message: "the shader does not compile: "
                             + (first.components(separatedBy: "error:").last ?? first).trimmingCharacters(in: .whitespaces), line: nil, reason: .shader)
        }
    }
}

/// The programs compiled so far, failures included: the same text in the same language always gives the same answer.
nonisolated final class ShaderLibrary: @unchecked Sendable {
    static let shared = ShaderLibrary()

    private let lock = NSLock()
    private var known: [String: Result<ShaderProgram, ShaderError>] = [:]
    private var pending: Set<String> = []
    private var revisionCount: UInt64 = 0
    private let device = MTLCreateSystemDefaultDevice()

    /// Bumped when a program asked for with `ready(_:)` arrives: what is shown must be drawn again.
    var revision: UInt64 { lock.lock(); defer { lock.unlock() }; return revisionCount }

    /// The languages have changed: what is shown must be drawn again.
    func languagesChanged() {
        lock.lock(); known.removeAll(); revisionCount &+= 1; lock.unlock()
    }

    private static func key(_ code: String, _ language: ShaderLanguage) -> String { language.stamp.uuidString + code }

    /// Compiles if need be (0.1 to 0.2 s): never on the display's thread.
    func program(_ code: String, _ languageID: String) -> Result<ShaderProgram, ShaderError> {
        guard let language = ShaderLanguages.reader(languageID) as? ShaderLanguage else {
            return .failure(ShaderError(message: "the extension '\(languageID)' is not installed", line: nil, reason: .absent, name: languageID))
        }
        let key = Self.key(code, language)
        lock.lock()
        if let k = known[key] { lock.unlock(); return k }
        lock.unlock()
        let r: Result<ShaderProgram, ShaderError>
        if let device {
            do { r = .success(try ShaderProgram(code, language, device: device)) }
            catch let e as ShaderError { r = .failure(e) }
            catch { r = .failure(ShaderError(message: error.localizedDescription, line: nil)) }
        } else {
            r = .failure(ShaderError(message: "no Metal device", line: nil))
        }
        lock.lock(); defer { lock.unlock() }
        // Another thread may have been quicker: one program per code.
        if let k = known[key] { return k }
        if known.count > 200 { known.removeAll() }
        known[key] = r
        return r
    }

    /// What a card draws.
    func program(_ shader: VideoShader) -> Result<ShaderProgram, ShaderError> { program(shader.drawn, shader.languageID) }

    /// The program if it is there, asked for apart otherwise. nil = not yet, or a code that does not work.
    func ready(_ shader: VideoShader) -> ShaderProgram? {
        guard let language = shader.reader as? ShaderLanguage else { return nil }
        let key = Self.key(shader.drawn, language)
        lock.lock(); defer { lock.unlock() }
        if let k = known[key] { return try? k.get() }
        guard pending.insert(key).inserted else { return nil }
        DispatchQueue.global(qos: .userInitiated).async { [self] in
            _ = program(shader)
            lock.lock(); pending.remove(key); revisionCount &+= 1; lock.unlock()
        }
        return nil
    }
}
