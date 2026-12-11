//
//  ShrincsnetTransaction.swift
//  BDKSwiftExampleWallet
//
//  Created by Matthew Ramsden on 12/10/26.
//

import Foundation

/// A transaction as shrincsnet's explorer describes it, in Esplora's JSON. Only what the wallet
/// reads is kept. What a transaction pays is not: the wallet reads that from its bytes.
struct ShrincsnetTransaction: Decodable, Equatable {
    struct Status: Decodable, Equatable {
        let confirmed: Bool
        let blockHeight: UInt32?
        let blockHash: String?
        let blockTime: UInt64?

        enum CodingKeys: String, CodingKey {
            case confirmed
            case blockHeight = "block_height"
            case blockHash = "block_hash"
            case blockTime = "block_time"
        }
    }

    struct Output: Decodable, Equatable {
        /// The output script, as hex.
        let scriptPubkey: String
        let value: UInt64

        enum CodingKeys: String, CodingKey {
            case scriptPubkey = "scriptpubkey"
            case value
        }
    }

    struct Input: Decodable, Equatable {
        /// The transaction and the output number this input spends.
        let txid: String
        let vout: UInt32
        /// The output itself. A coinbase input has none.
        let prevout: Output?
    }

    let txid: String
    let vin: [Input]
    let fee: UInt64
    let weight: UInt64
    let status: Status
}
