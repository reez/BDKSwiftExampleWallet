//
//  ShrincsnetServiceError.swift
//  BDKSwiftExampleWallet
//
//  Created by Matthew Ramsden on 12/10/26.
//

import Foundation

enum ShrincsnetServiceError: Error, Equatable {
    case invalidURL
    case explorer(status: Int, body: String)
    case refused(String)
    case wrongTransaction(txid: String)
    case noCoinCovers(amount: UInt64)
    case notBuiltHere
    case sendInProgress
    case signerRefused(String)
    case needsRecoveryWords
    case wrongServer
}

extension ShrincsnetServiceError: LocalizedError {
    var errorDescription: String? {
        switch self {
        case .invalidURL:
            return "The shrincsnet URL is not valid."
        case .explorer(let status, let body):
            return "The explorer answered \(status): \(body)"
        case .refused(let reason):
            return "Their node refused the spend: \(reason)"
        case .wrongTransaction(let txid):
            return "The explorer gave another transaction for \(txid)."
        case .noCoinCovers(let amount):
            return
                "No single coin covers \(amount) sats and the fee. A P2MR spend here uses one coin."
        case .sendInProgress:
            return "This transaction is already being sent."
        case .notBuiltHere:
            return "The wallet did not build this transaction."
        case .signerRefused(let reason):
            return "The signer refused: \(reason)"
        case .needsRecoveryWords:
            return "A P2MR wallet is made from recovery words, not from a descriptor or an xpub."
        case .wrongServer:
            return "P2MR addresses only work on shrincsnet. Choose the shrincsnet server."
        }
    }
}
