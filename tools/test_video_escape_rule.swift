// The rule of Esc over a full-screen picture (I-VID-13).
//
//   swiftc -parse-as-library objekat/Video/VideoEscapeRule.swift tools/test_video_escape_rule.swift -o /tmp/t && /tmp/t

@main
struct TestVideoEscapeRule {
    static func main() {
        var failures = 0, total = 0
        func check(_ label: String, _ got: Bool, _ want: Bool) {
            total += 1
            if got != want { failures += 1; print("FAIL \(label): \(got), expected \(want)") }
        }
        func rule(_ full: Bool, _ video: Int?, _ project: Int?, _ clicked: Bool) -> Bool {
            VideoEscapeRule.leavesFullScreen(isFullScreen: full, videoScreen: video, projectScreen: project,
                                             videoClickedLast: clicked)
        }
        check("not full screen", rule(false, 1, 1, true), false)
        check("covers the project's screen", rule(true, 1, 1, false), true)
        check("other screen, last click in the app", rule(true, 2, 1, false), false)
        check("other screen, last click on the picture", rule(true, 2, 1, true), true)
        check("same screen, clicked on the picture", rule(true, 1, 1, true), true)
        check("no project window shown", rule(true, 1, nil, false), true)
        check("unknown video screen", rule(true, nil, 1, false), true)
        print("\(total - failures)/\(total) assertions passed")
        if failures > 0 { fatalError("\(failures) failure(s)") }
    }
}
