import SwiftUI

@main
struct MainApp: App {
    @StateObject private var router = AppRouter()
    @StateObject private var keyboardConfiguration = KeyboardConfigurationState()
    @StateObject private var onboarding = OnboardingState()
    @StateObject private var reviewPrompt = RequestReviewManager()
    @StateObject private var customizationWalkthrough = CustomizationWalkthroughState()

    var body: some Scene {
        WindowGroup {
            #if HANIWORD_TEXT_PROBE
            if HaniWordTextProbe.mode == "candidates" {
                HaniWordCandidateScrollProbeView()
            } else if let mode = HaniWordTextProbe.mode {
                HaniWordTextProbeView(mode: mode)
                    .onAppear {
                        AppLaunchTasks.performInitialSetup()
                        HaniWordTextProbe.applyLaunchSettings()
                    }
            } else {
                root
            }
            #else
            root
            #endif
        }
    }

    private var root: some View {
        AppRootView()
            .environmentObject(router)
            .environmentObject(keyboardConfiguration)
            .environmentObject(onboarding)
            .environmentObject(reviewPrompt)
            .environmentObject(customizationWalkthrough)
            .onAppear {
                AppLaunchTasks.performInitialSetup()
            }
    }
}
