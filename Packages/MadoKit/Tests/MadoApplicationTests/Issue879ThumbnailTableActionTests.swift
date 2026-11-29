import Foundation
import Testing
import MadoApplication

// #879 WI-1 (EXT-06 T10, P7-12; ledger CAP-02, EXT-06): the Capture Thumbnail's hover actions gain 识别表格.
// Order from the pinned design/prototypes/picsee-browser/states/capture-thumbnail.html:122-130 (`?hover=1`: 拷贝,
// 标注, 在 Mado 中打开, 识别文字, 识别表格, 移到废纸篓; `?save=off`: 存储 first and no 移到废纸篓, 识别表格 kept).
// 识别文字 has no thumbnail entry yet (CAP-02), so 识别表格 follows 在 Mado 中打开.

private let png879 = Data([0x89, 0x50, 0x4E, 0x47, 8, 7, 9])

@Test(.timeLimit(.minutes(2))) func issue879ThumbnailOffersRecogniseTableBeforeTrashAndAfterOpen() {
    let saved = CaptureThumbnailState(png: png879, savedURL: URL(fileURLWithPath: "/Captures/a.png"), clipboard: .copied,
                                      folderDisplay: "~/Captures")
    let unsaved = CaptureThumbnailState(png: png879, savedURL: nil, clipboard: .notCopied, folderDisplay: "~/Captures")
    #expect(saved.actions == [.copy, .annotate, .openInMado, .recogniseTable, .moveToTrash])
    #expect(unsaved.actions == [.save, .copy, .annotate, .openInMado, .recogniseTable])
    #expect(CaptureThumbnailAction.recogniseTable.rawValue == "recogniseTable")
}
