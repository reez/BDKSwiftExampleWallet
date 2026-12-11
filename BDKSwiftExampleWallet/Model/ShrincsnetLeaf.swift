//
//  ShrincsnetLeaf.swift
//  BDKSwiftExampleWallet
//
//  Created by Matthew Ramsden on 12/10/26.
//

import Foundation

/// The two ways to spend a P2MR coin of the wallet's. Each coin is locked to a key of both kinds.
enum ShrincsnetLeaf: String, CaseIterable, Identifiable {
    /// The everyday key. Its signature is 132 bytes.
    case p521
    /// The post-quantum key. The wallet's signer keeps no count of signatures, so each one is
    /// the stateless kind: 5,777 bytes.
    case shrincs

    static let storageKey = "shrincsnetLeaf"

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .p521: return "P-521 (everyday)"
        case .shrincs: return "SHRINCS (post-quantum)"
        }
    }

    /// The leaf chosen in Settings.
    static func chosen(in defaults: UserDefaults) -> ShrincsnetLeaf {
        defaults.string(forKey: storageKey).flatMap(ShrincsnetLeaf.init) ?? .p521
    }
}
