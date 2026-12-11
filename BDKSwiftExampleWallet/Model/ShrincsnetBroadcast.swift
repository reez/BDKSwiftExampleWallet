//
//  ShrincsnetBroadcast.swift
//  BDKSwiftExampleWallet
//
//  Created by Matthew Ramsden on 12/10/26.
//

import Foundation

/// What shrincsnet's node said to a transaction.
enum ShrincsnetBroadcast: Equatable {
    case accepted(txid: String)
    case refused(reason: String)
}

extension ShrincsnetBroadcast {
    /// Reads the explorer's answer to a transaction it was handed. Only a script error, or
    /// Bitcoin Core's own refusal code in a 400, counts as their node refusing the spend.
    /// Any other answer says nothing about the spend, and is `nil`.
    static func reading(status: Int, body: String, txid: String) -> ShrincsnetBroadcast? {
        if status == 200, body == txid {
            return .accepted(txid: txid)
        }
        guard status == 400 else { return nil }
        if body.contains("script-verify-flag-failed") {
            return .refused(reason: body)
        }
        let prefix = "sendrawtransaction RPC error: "
        guard let error = object(body)["error"] as? String, error.hasPrefix(prefix),
            let code = object(String(error.dropFirst(prefix.count)))["code"] as? Int,
            code == -26
        else { return nil }
        return .refused(reason: body)
    }

    private static func object(_ text: String) -> [String: Any] {
        (try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? [String: Any] ?? [:]
    }
}
