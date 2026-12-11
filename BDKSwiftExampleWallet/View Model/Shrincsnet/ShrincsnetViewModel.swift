//
//  ShrincsnetViewModel.swift
//  BDKSwiftExampleWallet
//
//  Created by Matthew Ramsden on 12/10/26.
//

import BitcoinDevKit
import Foundation
import Observation
import ShrincsnetSigning

/// DEMOWARE, never for real funds. One coin on shrincsnet, spent through each of its two
/// leaves: BDK builds each spend, and a signer of its own signs it.
@MainActor
@Observable
class ShrincsnetViewModel {
    let shrincsnetClient: ShrincsnetClient

    var steps: [ShrincsnetStep] = ShrincsnetStep.Kind.allCases.map { ShrincsnetStep(kind: $0) }
    var isRunning = false

    /// What the faucet is asked for, and what each of the two spends pays on.
    private let ask: UInt64 = 100_000
    private let pay: [UInt64] = [60_000, 20_000]
    private let feeRate: UInt64 = 5
    private let wait: Duration = .seconds(600)

    init(shrincsnetClient: ShrincsnetClient = .live) {
        self.shrincsnetClient = shrincsnetClient
    }

    func run() async {
        guard !isRunning else { return }
        isRunning = true
        steps = ShrincsnetStep.Kind.allCases.map { ShrincsnetStep(kind: $0) }
        var current = ShrincsnetStep.Kind.address
        do {
            // A new seed each run. The signer's count of used SHRINCS keys lives as long as
            // the run does.
            var generator = SystemRandomNumberGenerator()
            let seed = Data(
                (0..<32).map { _ in UInt8.random(in: .min ... .max, using: &generator) }
            )
            let spender = try ShrincsnetSpender(seed: seed)

            start(.address)
            // Three addresses, each on a P-521 key and a SHRINCS key of its own: the faucet's
            // coin, the change of the first spend, the change of the second.
            let first = await spender.newAddress()
            let second = await spender.newAddress()
            let last = await spender.newAddress()
            add(.address, "Lock", "P2MR: a P-521 leaf and a SHRINCS leaf")
            add(.address, "Address", first.address, isIdentifier: true)
            finish(.address)

            current = .faucet
            start(.faucet)
            let paid = try await shrincsnetClient.requestCoins(first.address, ask)
            add(.faucet, "Asked for", "\(ask) sats")
            add(.faucet, transaction: paid)
            var coin = try await coin(paidBy: paid, to: first, spender: spender)
            add(.faucet, "Coin", "\(coin.txout.value.toSat()) sats, output \(coin.outpoint.vout)")
            finish(.faucet)

            current = .p521Spend
            start(.p521Spend)
            if try await shrincsnetClient.isTripwireTripped() {
                add(.p521Spend, "Tripwire", "Tripped: their node refuses every P-521 spend")
                set(.p521Spend, .skipped)
            } else {
                let spend = try await spender.spendP521(
                    coin: coin,
                    amount: pay[0],
                    change: second,
                    feeRate: feeRate
                )
                try await send(spend, step: .p521Spend, spender: spender)
                guard let change = try await spender.coin(paidBy: spend.transaction, to: second)
                else {
                    throw ShrincsnetServiceError.notPaid(txid: spend.txid, address: second.address)
                }
                coin = change
                finish(.p521Spend)
            }

            current = .shrincsSpend
            start(.shrincsSpend)
            let spend = try await spender.spendShrincs(
                coin: coin,
                amount: pay[1],
                change: last,
                feeRate: feeRate
            )
            try await send(spend, step: .shrincsSpend, spender: spender)
            finish(.shrincsSpend)
        } catch  where Self.isCancellation(error) {
            // Leaving the screen stops the run. That is not a failure of the step.
            set(current, .waiting)
        } catch {
            add(current, "Stopped", error.localizedDescription)
            set(current, .failed)
        }
        isRunning = false
    }

    /// The faucet's coin, read from its own transaction once the explorer has it.
    private func coin(
        paidBy txid: String,
        to address: SignerAddress,
        spender: ShrincsnetSpender
    ) async throws -> ShrincsnetCoin {
        let deadline = ContinuousClock.now + wait
        var waitingFor = "the explorer does not show \(txid)"
        while true {
            // One answer that fails is a reason to ask again, not to give the coin up.
            var hex: String?
            do {
                hex = try await shrincsnetClient.transactionHex(txid)
            } catch  where !Self.isCancellation(error) {
                waitingFor = error.localizedDescription
            }
            if let hex {
                guard let coin = try await spender.coin(paidBy: hex, to: address) else {
                    throw ShrincsnetServiceError.notPaid(txid: txid, address: address.address)
                }
                return coin
            }
            guard ContinuousClock.now < deadline else {
                throw ShrincsnetServiceError.timedOut(waitingFor)
            }
            try await Task.sleep(for: .seconds(3))
        }
    }

    private static func isCancellation(_ error: Error) -> Bool {
        error is CancellationError || (error as? URLError)?.code == .cancelled
    }

    /// Sends the spend with one bit of its signature changed, which their node must refuse,
    /// then as it is.
    private func send(
        _ spend: SignedSpend,
        step: ShrincsnetStep.Kind,
        spender: ShrincsnetSpender
    ) async throws {
        let size = try await spender.measure(spend)
        add(step, "Witness", size.witness.map(String.init).joined(separator: ", ") + " bytes")
        add(step, "Spend", "\(size.vsize) vB, fee \(spend.fee) sats")

        let broken = try await spender.withOneSignatureBitChanged(spend)
        switch try await shrincsnetClient.broadcast(broken, spend.txid) {
        case .accepted(let txid):
            throw ShrincsnetServiceError.acceptedBrokenSignature(txid: txid)
        case .refused(let reason):
            add(step, "One bit off", "Their node refused it: \(reason)")
        }

        switch try await shrincsnetClient.broadcast(spend.transaction, spend.txid) {
        case .accepted(let txid):
            add(step, "As it is", "Their node accepted it")
            add(step, transaction: txid)
        case .refused(let reason):
            throw ShrincsnetServiceError.refused(reason)
        }
    }

    private func index(_ kind: ShrincsnetStep.Kind) -> Int {
        kind.rawValue
    }

    private func start(_ kind: ShrincsnetStep.Kind) {
        steps[index(kind)].status = .running
    }

    private func finish(_ kind: ShrincsnetStep.Kind) {
        steps[index(kind)].status = .done
    }

    private func set(_ kind: ShrincsnetStep.Kind, _ status: ShrincsnetStep.Status) {
        steps[index(kind)].status = status
    }

    private func add(
        _ kind: ShrincsnetStep.Kind,
        _ label: String,
        _ value: String,
        isIdentifier: Bool = false
    ) {
        steps[index(kind)].lines.append(
            .init(label: label, value: value, isIdentifier: isIdentifier)
        )
    }

    private func add(_ kind: ShrincsnetStep.Kind, transaction txid: String) {
        steps[index(kind)].lines.append(
            .init(
                label: "Transaction",
                value: txid,
                isIdentifier: true,
                url: shrincsnetClient.transactionURL(txid)
            )
        )
    }
}
