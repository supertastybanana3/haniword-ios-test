import AzooKeyUtils
import KeyboardViews

enum AppLaunchTasks {
    @MainActor
    static func performInitialSetup() {
        SemiStaticStates.shared.setup()
        SharedStore.setInitialAppVersion()
        SharedStore.setLastAppVersion()

        var messageManager = MessageManager()
        messageManager.getMessagesContainerAppShouldMakeWhichDone().forEach {
            messageManager.done($0.id)
        }

        if let initialVersion = SharedStore.initialAppVersion, initialVersion > .azooKey_v2_2_2 {
            KeepDeprecatedShiftKeyBehavior.value = false
        }

        if let initialVersion = SharedStore.initialAppVersion,
           initialVersion >= .azooKey_v3_1,
           UseShiftKey.get() == nil {
            UseShiftKey.value = true
        }
    }

    @MainActor
    static func performMaintenance() async {
        do {
            try await HotfixDictionaryV1.updateIfRequired()
        } catch {
            print(error)
        }
        UserDictionaryMigrationRunner.runIfNeeded()
        // HaniWord: 変換の候補に絵文字を出す辞書を、まだ書き出していなければ書き出す
        HaniWordEmojiDictionaryMaintenance.runIfNeeded()
    }
}
