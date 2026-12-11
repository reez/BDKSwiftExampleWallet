//
//  AddressType+Extensions.swift
//  BDKSwiftExampleWallet
//
//  Created by Matthew Ramsden on 7/23/25.
//

import Foundation

enum AddressType: String, CaseIterable {
    case bip86 = "bip86"
    case bip84 = "bip84"
    /// Pay to Merkle Root, with a P-521 leaf and a SHRINCS leaf. Only on shrincsnet.
    case p2mr = "p2mr"

    var description: String {
        switch self {
        case .bip86: return "bip86"
        case .bip84: return "bip84"
        case .p2mr: return "p2mr"
        }
    }

    var displayName: String {
        switch self {
        case .bip86: return "BIP86 (Taproot)"
        case .bip84: return "BIP84 (SegWit)"
        case .p2mr: return "P2MR (Post-Quantum)"
        }
    }

    /// Whether the wallet's descriptors restore it. A P2MR wallet's are the Taproot ones that
    /// BDK builds its spends with: they are never paid, and restoring them finds no coins.
    var hasDescriptorBackup: Bool {
        switch self {
        case .bip86, .bip84: return true
        case .p2mr: return false
        }
    }

    init?(stringValue: String) {
        switch stringValue {
        case "bip86": self = .bip86
        case "bip84": self = .bip84
        case "p2mr": self = .p2mr
        default: return nil
        }
    }
}
