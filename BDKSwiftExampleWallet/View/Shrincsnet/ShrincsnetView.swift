//
//  ShrincsnetView.swift
//  BDKSwiftExampleWallet
//
//  Created by Matthew Ramsden on 12/10/26.
//

import BitcoinUI
import SwiftUI

struct ShrincsnetView: View {
    @State private var viewModel: ShrincsnetViewModel
    @State private var run: Task<Void, Never>?

    /// The view owns its view model, so a run is not lost when a parent view is drawn again.
    init(shrincsnetClient: ShrincsnetClient = .live) {
        _viewModel = State(initialValue: ShrincsnetViewModel(shrincsnetClient: shrincsnetClient))
    }

    var body: some View {
        Form {
            Section {
                Text(
                    "A coin with a P-521 leaf and a SHRINCS leaf, spent through each on shrincsnet. BDK builds each spend and a signer of its own signs it."
                )
                Text("Demo only. A prototype signet with test coins. Never for real funds.")
                    .foregroundStyle(.secondary)
                Button {
                    run = Task { await viewModel.run() }
                } label: {
                    Text(viewModel.isRunning ? "Running" : "Run")
                }
                .foregroundStyle(Color.bitcoinOrange)
                .disabled(viewModel.isRunning)
            }

            ForEach(viewModel.steps) { step in
                ShrincsnetStepView(step: step)
            }
        }
        .navigationTitle("Post-Quantum Spend")
        .navigationBarTitleDisplayMode(.inline)
        .onDisappear {
            run?.cancel()
        }
    }
}

#if DEBUG
    #Preview {
        NavigationStack {
            ShrincsnetView(shrincsnetClient: .mock)
        }
    }
#endif
