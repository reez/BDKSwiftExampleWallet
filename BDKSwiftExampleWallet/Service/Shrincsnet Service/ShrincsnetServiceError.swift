//
//  ShrincsnetServiceError.swift
//  BDKSwiftExampleWallet
//
//  Created by Matthew Ramsden on 12/10/26.
//

import Foundation

enum ShrincsnetServiceError: Error, Equatable {
    case invalidURL
    case faucet(status: Int, body: String)
    case explorer(status: Int, body: String)
    case timedOut(String)
    case tooMuchWork(bits: Int)
    case notPaid(txid: String, address: String)
    case acceptedBrokenSignature(txid: String)
    case refused(String)
    case malformedTransaction
    case wrongTransaction(txid: String)
    case noCoinCovers(amount: UInt64)
    case notBuiltHere
    case signerRefused(String)
    case needsRecoveryWords
    case wrongServer
}

extension ShrincsnetServiceError: LocalizedError {
    var errorDescription: String? {
        switch self {
        case .invalidURL:
            return "The shrincsnet URL is not valid."
        case .faucet(let status, let body):
            return "The faucet answered \(status): \(body)"
        case .explorer(let status, let body):
            return "The explorer answered \(status): \(body)"
        case .timedOut(let waitingFor):
            return "Gave up waiting: \(waitingFor)"
        case .tooMuchWork(let bits):
            return "The faucet asks for \(bits) bits of work, which is too much to do here."
        case .notPaid(let txid, let address):
            return "\(txid) does not pay \(address)"
        case .acceptedBrokenSignature(let txid):
            return "Their node took a spend with a broken signature: \(txid)"
        case .refused(let reason):
            return "Their node refused the spend: \(reason)"
        case .malformedTransaction:
            return "The signature is not where the transaction should have it."
        case .wrongTransaction(let txid):
            return "The explorer gave another transaction for \(txid)."
        case .noCoinCovers(let amount):
            return
                "No single coin covers \(amount) sats and the fee. A P2MR spend here uses one coin."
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
