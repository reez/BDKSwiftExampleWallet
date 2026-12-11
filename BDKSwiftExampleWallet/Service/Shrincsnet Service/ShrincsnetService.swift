//
//  ShrincsnetService.swift
//  BDKSwiftExampleWallet
//
//  Created by Matthew Ramsden on 12/10/26.
//

import Foundation

/// shrincsnet is a prototype signet for post-quantum spends. Its coins are test coins.
private struct ShrincsnetService {
    static let explorer = Constants.Networks.Signet.Shrincsnet.explorer

    private func send(
        _ string: String,
        post: (contentType: String, body: Data)? = nil
    ) async throws -> (status: Int, body: String) {
        guard let url = URL(string: string) else { throw ShrincsnetServiceError.invalidURL }
        var request = URLRequest(url: url)
        if let post {
            request.httpMethod = "POST"
            request.setValue(post.contentType, forHTTPHeaderField: "Content-Type")
            request.httpBody = post.body
        }
        // The explorer can take a while over an address. Past this, it is treated as down.
        request.timeoutInterval = 45
        let (data, response) = try await URLSession.shared.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        let body = String(decoding: data, as: UTF8.self)
        if status == 200 {
            return (status, body.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        // A refusal is a line of text. A server that is down answers with a page: its start
        // is enough.
        let start = body.split(whereSeparator: \.isWhitespace).joined(separator: " ").prefix(200)
        return (status, String(start))
    }

    private func object(_ body: String) -> [String: Any] {
        (try? JSONSerialization.jsonObject(with: Data(body.utf8))) as? [String: Any] ?? [:]
    }

    /// A transaction as hex, or `nil` while the explorer does not have it yet.
    func transactionHex(txid: String) async throws -> String? {
        let answer = try await send("\(Self.explorer)/api/tx/\(txid)/hex")
        switch answer.status {
        case 200: return answer.body
        case 404: return nil
        default: throw ShrincsnetServiceError.explorer(status: answer.status, body: answer.body)
        }
    }

    /// The transactions that pay `address` or spend from it, newest first. The explorer gives
    /// them a page at a time: the first page, or the page that follows the transaction
    /// `after`.
    func addressTransactions(
        address: String,
        after: String?
    ) async throws -> [ShrincsnetTransaction] {
        let page = after.map { "?after_txid=\($0)" } ?? ""
        let answer = try await send("\(Self.explorer)/api/address/\(address)/txs\(page)")
        guard answer.status == 200,
            let transactions = try? JSONDecoder().decode(
                [ShrincsnetTransaction].self,
                from: Data(answer.body.utf8)
            )
        else { throw ShrincsnetServiceError.explorer(status: answer.status, body: answer.body) }
        return transactions
    }

    /// Whether their node's Tripwire is tripped, which ends every spend through a P-521 leaf.
    func isTripwireTripped() async throws -> Bool {
        let answer = try await send("\(Self.explorer)/api/v1/p2mr/tripwire")
        guard let tripped = object(answer.body)["tripped"] as? Bool else {
            throw ShrincsnetServiceError.explorer(status: answer.status, body: answer.body)
        }
        return tripped
    }

    /// Hands a transaction to their node, through the explorer.
    func broadcast(transactionHex: String, txid: String) async throws -> ShrincsnetBroadcast {
        let answer = try await send(
            "\(Self.explorer)/api/tx",
            post: ("text/plain", Data(transactionHex.utf8))
        )
        guard
            let read = ShrincsnetBroadcast.reading(
                status: answer.status,
                body: answer.body,
                txid: txid
            )
        else { throw ShrincsnetServiceError.explorer(status: answer.status, body: answer.body) }
        return read
    }
}

struct ShrincsnetClient {
    let transactionHex: (_ txid: String) async throws -> String?
    let addressTransactions:
        (_ address: String, _ after: String?) async throws -> [ShrincsnetTransaction]
    let isTripwireTripped: () async throws -> Bool
    let broadcast: (_ transactionHex: String, _ txid: String) async throws -> ShrincsnetBroadcast
}

extension ShrincsnetClient {
    static let live = Self(
        transactionHex: { try await ShrincsnetService().transactionHex(txid: $0) },
        addressTransactions: {
            try await ShrincsnetService().addressTransactions(address: $0, after: $1)
        },
        isTripwireTripped: { try await ShrincsnetService().isTripwireTripped() },
        broadcast: { try await ShrincsnetService().broadcast(transactionHex: $0, txid: $1) }
    )
}
