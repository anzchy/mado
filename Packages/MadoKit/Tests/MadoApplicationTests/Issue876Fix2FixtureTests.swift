import Foundation
import Testing
@testable import MadoApplication

@Test(.timeLimit(.minutes(2)))
func issue876Fix2SharedTransportKeepsCancellationChecksAroundStart() async {
    let request = URLRequest(url: URL(string: "https://api.deepseek.com/chat/completions")!)
    let destination = HTTPDestination.consentedHost(host: "api.deepseek.com", port: nil)
    let transport = RecordingTransport869()
    let cancelledBefore = Task {
        withUnsafeCurrentTask { $0?.cancel() }
        do {
            _ = try await transport.send(request, to: destination, onStart: {}, onLoad: {})
            return false
        } catch is CancellationError { return true }
        catch { return false }
    }
    #expect(await cancelledBefore.value)
    #expect(await transport.callCount == 0)

    let cancelledDuring = Task {
        do {
            _ = try await transport.send(request, to: destination, onStart: {
                withUnsafeCurrentTask { $0?.cancel() }
            }, onLoad: {})
            return false
        } catch is CancellationError { return true }
        catch { return false }
    }
    #expect(await cancelledDuring.value)
    #expect(await transport.callCount == 0)
}
