import Foundation
import Testing
@testable import Observatory

@MainActor
struct AdifPictures {
    @Test(.enabled(if: PanelPictures.folder != nil)) func adif() async throws {
        let store = try LoggerTest.store(), folder = LoggerTest.temporaryFolder(), file = folder.appending(path: "log.adi")
        try Data(("<EOH>" + (0..<120).map { "<CALL:\("K\($0)A".count)>K\($0)A<QSO_DATE:8>20260301<BAND:3>40M<MODE:3>SSB<EOR>" }.joined()
            + "<CALL:3>K1A<EOR>").utf8).write(to: file)
        let settings = LoggerSettingsStore(url: nil)
        let model = AdifModel(importer: AdifImporter(store: store, backupFolder: folder), settings: settings, feedState: nil)
        await model.importFile(file).value
        try PanelPictures.draw(AdifPanelView(model: model, settings: LoggerSettingsModel(store: settings, secrets: MemorySecretStore())), name: "adif", size: CGSize(width: 540, height: 900))
    }
}
