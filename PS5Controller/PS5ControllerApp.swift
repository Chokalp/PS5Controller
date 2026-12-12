//
//  PS5ControllerApp.swift
//  PS5Controller
//

import SwiftUI

@main
struct PS5ControllerApp: App {
    @StateObject private var link = ConsoleLink()
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            MainShell()
                .environmentObject(link)
                .preferredColorScheme(.dark)
        }
        .onChange(of: scenePhase, initial: true) { _, phase in
            switch phase {
            case .active: link.start()          // listen for the PS5 again
            case .background: link.stop()       // remove the virtual controller cleanly
            default: break
            }
        }
    }
}
