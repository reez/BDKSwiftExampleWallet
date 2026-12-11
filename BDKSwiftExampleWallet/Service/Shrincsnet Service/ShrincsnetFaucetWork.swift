//
//  ShrincsnetFaucetWork.swift
//  BDKSwiftExampleWallet
//
//  Created by Matthew Ramsden on 12/10/26.
//

import CryptoKit
import Foundation

/// The work shrincsnet's faucet asks for before it pays: a nonce that gives
/// `sha256("<challenge>:<nonce>")` a number of leading zero bits.
enum ShrincsnetFaucetWork {
    static func leadingZeroBits(challenge: String, nonce: UInt64) -> Int {
        var zeros = 0
        for byte in SHA256.hash(data: Data("\(challenge):\(nonce)".utf8)) {
            zeros += byte.leadingZeroBitCount
            if byte != 0 { break }
        }
        return zeros
    }

    /// The most work this will do: about four billion hashes. A faucet that asks for more is
    /// refused, since the search would not end in any useful time.
    static let mostBits = 32

    /// The first nonce that does the work. Stops when its task is cancelled.
    static func nonce(challenge: String, bits: Int) throws -> UInt64 {
        guard bits <= mostBits else { throw ShrincsnetServiceError.tooMuchWork(bits: bits) }
        var nonce: UInt64 = 0
        while leadingZeroBits(challenge: challenge, nonce: nonce) < bits {
            nonce += 1
            if nonce.isMultiple(of: 4096) {
                try Task.checkCancellation()
            }
        }
        return nonce
    }
}
