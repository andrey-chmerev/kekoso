import Foundation

/// Постоянный индикатор живёт отдельно от краткой панели старта и не зависит от диктовки.
@MainActor
protocol CallRecordingIndicatorPresenting: AnyObject {
    func show()
    func hide()
}
