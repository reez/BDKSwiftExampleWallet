//
//  ShrincsnetStepView.swift
//  BDKSwiftExampleWallet
//
//  Created by Matthew Ramsden on 12/10/26.
//

import SwiftUI

struct ShrincsnetStepView: View {
    let step: ShrincsnetStep

    var body: some View {
        Section {
            ForEach(step.lines) { line in
                VStack(alignment: .leading) {
                    Text(line.label)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Text(line.value)
                        .font(.footnote)
                        .fontDesign(.monospaced)
                        .lineLimit(line.isIdentifier ? 1 : nil)
                        .truncationMode(.middle)
                        .textSelection(.enabled)
                    if let url = line.url {
                        Link("View on the explorer", destination: url)
                            .font(.footnote)
                    }
                }
            }
        } header: {
            HStack {
                Text(step.title)
                Spacer()
                switch step.status {
                case .waiting:
                    EmptyView()
                case .running:
                    ProgressView()
                case .done:
                    Label("Done", systemImage: "checkmark.circle.fill")
                        .labelStyle(.iconOnly)
                        .foregroundStyle(.green)
                case .skipped:
                    Label("Skipped", systemImage: "forward.circle")
                        .labelStyle(.iconOnly)
                        .foregroundStyle(.secondary)
                case .failed:
                    Label("Failed", systemImage: "xmark.circle.fill")
                        .labelStyle(.iconOnly)
                        .foregroundStyle(.red)
                }
            }
        }
    }
}

#if DEBUG
    #Preview {
        Form {
            ShrincsnetStepView(
                step: .init(
                    kind: .address,
                    status: .done,
                    lines: [
                        .init(
                            label: "Address",
                            value: "tb1z74xus278svy644h5cusrqmrrpd9tpyl0rfp3xd2uc8rdmrkf39rsw43jzf",
                            isIdentifier: true
                        )
                    ]
                )
            )
        }
    }
#endif
