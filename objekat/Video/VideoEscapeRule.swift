/// What Esc does with a picture that fills a screen (I-VID-13). Pure, so that it compiles alone
/// (tools/test_video_escape_rule.swift).
enum VideoEscapeRule {

    /// True: Esc gives the old frame back and does NOTHING else. False: Esc goes its usual way.
    ///
    /// - Parameters:
    ///   - videoScreen: the screen the picture fills (nil = unknown).
    ///   - projectScreen: the screen of the project window; nil when it shows nowhere (closed, hidden).
    ///   - videoClickedLast: the last click in the app was on the picture.
    static func leavesFullScreen(isFullScreen: Bool, videoScreen: Int?, projectScreen: Int?,
                                 videoClickedLast: Bool) -> Bool {
        guard isFullScreen else { return false }
        if videoClickedLast { return true }
        guard let videoScreen, let projectScreen else { return true }
        return videoScreen == projectScreen
    }
}
