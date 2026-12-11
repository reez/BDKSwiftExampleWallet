//
//  ShrincsnetStep.swift
//  BDKSwiftExampleWallet
//
//  Created by Matthew Ramsden on 12/10/26.
//

import Foundation

/// One step of the shrincsnet demo, and what it has to show so far.
struct ShrincsnetStep: Identifiable {
    enum Kind: Int, CaseIterable {
        case address
        case faucet
        case p521Spend
        case shrincsSpend
    }

    enum Status: Equatable {
        case waiting
        case running
        case done
        case skipped
        case failed
    }

    struct Line: Identifiable {
        let id = UUID()
        let label: String
        let value: String
        /// An address or a txid: shown on one line, never broken across two.
        var isIdentifier = false
        var url: URL?
    }

    let kind: Kind
    var status: Status = .waiting
    var lines: [Line] = []

    var id: Int { kind.rawValue }

    var title: String {
        switch kind {
        case .address: return "1. The signer's keys and their address"
        case .faucet: return "2. The faucet pays it"
        case .p521Spend: return "3. BDK builds, the P-521 key signs"
        case .shrincsSpend: return "4. BDK builds, the SHRINCS key signs"
        }
    }
}
