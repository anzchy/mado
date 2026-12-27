import Foundation
import MadoInfrastructure

// #1107 (ADR-0024): the bundled text recognition service. It stays alive between requests, takes no more after its
// recogniser failed, and ends after a minute without a request (TextRecognitionServiceHost).

#if DEBUG
/// Debug test builds only: this exact image fails here as a purged recogniser would, so a harness can show that the
/// next attempt runs in another process. Release builds do not contain it.
private let failingImage: Data? = Data("mado-test-1107-recognition-failed".utf8)
#else
private let failingImage: Data? = nil
#endif

let host = TextRecognitionServiceHost.bundled(failingImage: failingImage, exit: { exit(0) })
let listener = NSXPCListener.service()
listener.delegate = host
listener.resume()
