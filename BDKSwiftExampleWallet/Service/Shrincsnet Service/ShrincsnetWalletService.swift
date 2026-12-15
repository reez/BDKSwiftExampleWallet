//
//  ShrincsnetWalletService.swift
//  BDKSwiftExampleWallet
//
//  Created by Matthew Ramsden on 12/10/26.
//

import BitcoinDevKit
import Foundation
import ShrincsnetSigning

/// DEMOWARE, never for real funds. A wallet of P2MR coins on shrincsnet, answering the calls
/// the app makes of its BDK wallet.
///
/// BDK has no descriptor for these coins, so its wallet cannot hold them. This asks
/// shrincsnet's explorer what each address has been paid, and hands BDK one coin at a time, as
/// a foreign coin, to build a spend of. The walkthrough's signer signs it, through the leaf
/// chosen in Settings.
///
/// The signer is made again from the recovery words each time the app starts, so it keeps no
/// count of SHRINCS signatures, and every SHRINCS signature is the large stateless kind. What
/// the wallet has been paid is kept in memory and asked for again after a start.
final class ShrincsnetWalletService {
    static let addressCountKey = "shrincsnetAddressCount"
    /// A full scan stops after this many addresses in a row that nothing has paid.
    static let stopGap = 3

    private struct Entry {
        let transaction: Transaction
        let chainPosition: ChainPosition
        let sent: UInt64
        let received: UInt64
        let fee: UInt64
        let weight: UInt64
    }

    private struct Unspent {
        let coin: ShrincsnetCoin
        let chainPosition: ChainPosition
        let index: Int
        /// The coin is the change of a spend of the wallet's own.
        let isOwnChange: Bool
    }

    /// A PSBT the wallet built and has not sent yet: the coin it spends, and how its fee was set.
    private struct Built {
        let coin: ShrincsnetCoin
        let leaf: ShrincsnetLeaf
        let signatureBytes: UInt64
    }

    /// A spend their node took, kept until the explorer lists it.
    private struct Pending {
        let txid: String
        let entry: Entry
        let spent: String
        let created: [Unspent]
    }

    /// What the explorer answered about one address, and the number of the question.
    private struct Answer {
        let asking: Int
        let transactions: [ShrincsnetTransaction]
    }

    private let lock = NSLock()
    private let signer: ShrincsnetSigner
    private let shrincsnetClient: ShrincsnetClient
    private let defaults: UserDefaults

    private var addresses: [SignerAddress]
    private var used: Set<Int>
    private var entries: [String: Entry] = [:]
    private var unspent: [Unspent] = []
    private var rawTransactions: [String: Transaction] = [:]
    private var built: [String: Built] = [:]
    /// Transactions being signed or waiting for a broadcast answer.
    private var sending: Set<String> = []
    /// In the order they were sent: a later one may spend the change of an earlier one.
    private var pending: [Pending] = []
    private var isTripwireTripped = false
    /// The number of the question that the Tripwire's answer came to.
    private var tripwireAsking = 0
    /// The explorer's answer about each address, from the first on. Questions are numbered
    /// as they are asked.
    private var answers: [Answer] = []
    private var asked = 0

    /// `seed` is 32 bytes. The signer makes its addresses again, in the order it first made
    /// them: as many as `defaults` says the wallet has.
    init(
        seed: Data,
        shrincsnetClient: ShrincsnetClient = .live,
        defaults: UserDefaults = .standard
    ) throws {
        let signer = try ShrincsnetSigner(seed: seed, policy: .statelessOnly)
        let count = defaults.integer(forKey: Self.addressCountKey)
        self.signer = signer
        self.shrincsnetClient = shrincsnetClient
        self.defaults = defaults
        self.addresses = (0..<count).map { _ in signer.newAddress() }
        // A new address is only made once the one before it has been paid. So until the
        // explorer has been asked, every address but the newest counts as used.
        self.used = Set(0..<max(count - 1, 0))
    }

    /// The signer's seed, from the wallet's recovery words. No standard says how a P2MR
    /// signer's keys follow from recovery words, so the path is made up here.
    static func seed(mnemonic: Mnemonic, networkKind: NetworkKind) throws -> Data {
        let master = DescriptorSecretKey(
            networkKind: networkKind,
            mnemonic: mnemonic,
            password: nil
        )
        return try master.derive(path: DerivationPath(path: "m/360'/1'/0'")).secretBytes()
    }

    // MARK: - Receive

    /// The first address after the last one that has been paid. An address has keys of its
    /// own, so a new one is only made when there is none left unused.
    func nextUnusedAddress() -> SignerAddress {
        locked { unusedAddress() }
    }

    // MARK: - Balance and activity

    func balance() -> Balance {
        var confirmed: UInt64 = 0
        var trustedPending: UInt64 = 0
        var untrustedPending: UInt64 = 0
        for item in locked({ unspent }) {
            let value = item.coin.txout.value.toSat()
            switch item.chainPosition {
            case .confirmed: confirmed += value
            case .unconfirmed where item.isOwnChange: trustedPending += value
            case .unconfirmed: untrustedPending += value
            }
        }
        return Balance(
            immature: Amount.fromSat(satoshi: 0),
            trustedPending: Amount.fromSat(satoshi: trustedPending),
            untrustedPending: Amount.fromSat(satoshi: untrustedPending),
            confirmed: Amount.fromSat(satoshi: confirmed),
            trustedSpendable: Amount.fromSat(satoshi: confirmed + trustedPending),
            total: Amount.fromSat(satoshi: confirmed + trustedPending + untrustedPending)
        )
    }

    /// Newest first, as the app lists its BDK wallet's.
    func transactions() -> [CanonicalTx] {
        locked { entries }
            .sorted { first, second in
                let (one, other) = (first.value.chainPosition, second.value.chainPosition)
                if one.isBefore(other) { return true }
                if other.isBefore(one) { return false }
                return first.key < second.key
            }
            .map {
                CanonicalTx(
                    transaction: $0.value.transaction,
                    chainPosition: $0.value.chainPosition
                )
            }
    }

    func txDetails(txid: Txid) -> TxDetails? {
        guard let entry = locked({ entries[txid.description] }) else { return nil }
        return TxDetails(
            txid: txid,
            sent: Amount.fromSat(satoshi: entry.sent),
            received: Amount.fromSat(satoshi: entry.received),
            fee: Amount.fromSat(satoshi: entry.fee),
            feeRate: FeeRate.fromSatPerKwu(satKwu: entry.fee * 1000 / max(entry.weight, 1)),
            balanceDelta: Int64(entry.received) - Int64(entry.sent),
            chainPosition: entry.chainPosition,
            tx: entry.transaction
        )
    }

    func listUnspent() -> [LocalOutput] {
        locked { unspent }.map {
            LocalOutput(
                outpoint: $0.coin.outpoint,
                txout: $0.coin.txout,
                keychain: .external,
                isSpent: false,
                derivationIndex: UInt32($0.index),
                chainPosition: $0.chainPosition
            )
        }
    }

    func sentAndReceived(tx: Transaction) -> SentAndReceivedValues {
        let txid = tx.computeTxid().description
        return locked {
            let scripts = scriptIndex()
            let received = tx.output()
                .filter { scripts[$0.scriptPubkey.toBytes()] != nil }
                .reduce(0) { $0 + $1.value.toSat() }
            let sent = entries[txid]?.sent ?? built[txid]?.coin.txout.value.toSat() ?? 0
            return SentAndReceivedValues(
                sent: Amount.fromSat(satoshi: sent),
                received: Amount.fromSat(satoshi: received)
            )
        }
    }

    /// The fee of a transaction the wallet built or the explorer listed. BDK's wallet cannot
    /// say: it does not know the coin being spent.
    func calculateFee(tx: Transaction) throws -> Amount {
        let txid = tx.computeTxid().description
        return try locked {
            if let built = built[txid] {
                let paid = tx.output().reduce(0) { $0 + $1.value.toSat() }
                return Amount.fromSat(satoshi: built.coin.txout.value.toSat() - paid)
            }
            guard let entry = entries[txid] else { throw ShrincsnetServiceError.notBuiltHere }
            return Amount.fromSat(satoshi: entry.fee)
        }
    }

    func calculateFeeRate(tx: Transaction) throws -> UInt64 {
        let fee = try calculateFee(tx: tx).toSat()
        let vsize = max(tx.vsize(), 1)
        return (fee + vsize - 1) / vsize
    }

    // MARK: - Sync

    /// Asks the explorer what every address has been paid. One question for each address:
    /// its history also says which of its coins are spent.
    func sync(inspect: @escaping (Script, UInt64) -> Void = { _, _ in }) async throws {
        let addresses = locked { self.addresses }
        var answers: [Answer] = []
        // One address at a time, so that no question waits behind another. The explorer
        // has taken more than 20 s over one of these.
        for address in addresses {
            answers.append(try await everyTransaction(of: address))
            inspect(Script(rawOutputScript: address.scriptPubkey), UInt64(addresses.count))
        }
        try await show(answers)
    }

    /// Finds the wallet's addresses again from the recovery words alone. Addresses are made
    /// in order, so the scan walks them in order, past the ones the wallet already has, and
    /// stops after `stopGap` in a row that nothing has paid.
    func fullScan(inspect: @escaping (UInt32, Script) -> Void = { _, _ in }) async throws {
        var answers: [Answer] = []
        var unusedInARow = 0
        while unusedInARow < Self.stopGap || answers.count < locked({ addresses.count }) {
            let address = locked { self.address(at: answers.count) }
            let answer = try await everyTransaction(of: address)
            inspect(UInt32(answers.count), Script(rawOutputScript: address.scriptPubkey))
            unusedInARow = answer.transactions.isEmpty ? unusedInARow + 1 : 0
            answers.append(answer)
        }
        try await show(answers)
    }

    // MARK: - Send

    /// BDK's PSBT for a payment of `amount` to `address`, built by `wallet` from one coin: the
    /// smallest that covers it. The signer signs for one coin at a time.
    func buildTransaction(
        wallet: Wallet,
        address: String,
        amount: UInt64,
        feeRate: UInt64,
        network: Network
    ) throws -> Psbt {
        let payTo = try Address(address: address, network: network).scriptPubkey()
        return try locked {
            // A tripped Tripwire means their node refuses every P-521 spend.
            let leaf = isTripwireTripped ? .shrincs : ShrincsnetLeaf.chosen(in: defaults)
            let change = unusedAddress()
            let coins = unspent.map(\.coin)
                .sorted { $0.txout.value.toSat() < $1.txout.value.toSat() }
            for coin in coins {
                do {
                    let budget = try budget(coin: coin, leaf: leaf)
                    let psbt = try ShrincsnetPsbt.build(
                        wallet: wallet,
                        coin: coin,
                        satisfactionWeight: budget.satisfactionWeight,
                        payTo: payTo,
                        amount: amount,
                        change: change,
                        feeRate: feeRate
                    )
                    built[try psbt.extractTx().computeTxid().description] = Built(
                        coin: coin,
                        leaf: leaf,
                        signatureBytes: budget.signatureBytes
                    )
                    return psbt
                } catch CreateTxError.CoinSelection {
                    // The coin does not cover the amount and the fee. The next one is larger.
                    continue
                }
            }
            throw ShrincsnetServiceError.noCoinCovers(amount: amount)
        }
    }

    /// Has the signer sign a PSBT that `buildTransaction` made, and hands the transaction to
    /// their node.
    func send(psbt: Psbt) async throws -> Txid {
        let txid = try psbt.extractTx().computeTxid()
        let id = txid.description
        // Reserve the transaction before signing. A refusal or network error leaves it
        // available to retry, and no lock is held while waiting for the node.
        let built = try locked {
            guard let payment = self.built[id] else { throw ShrincsnetServiceError.notBuiltHere }
            guard sending.insert(id).inserted else { throw ShrincsnetServiceError.sendInProgress }
            return payment
        }
        defer { locked { _ = sending.remove(id) } }
        let signed = try sign(psbt, built)
        switch try await shrincsnetClient.broadcast(signed.transaction, signed.txid) {
        case .accepted:
            try record(signed, built)
            return txid
        case .refused(let reason):
            throw ShrincsnetServiceError.refused(reason)
        }
    }

    // MARK: - Private

    private func locked<T>(_ body: () throws -> T) rethrows -> T {
        lock.lock()
        defer { lock.unlock() }
        return try body()
    }

    private func unusedAddress() -> SignerAddress {
        rememberAddressCount()
        return address(at: used.max().map { $0 + 1 } ?? 0)
    }

    /// Address number `index`, made now if the signer has not got that far.
    private func address(at index: Int) -> SignerAddress {
        while addresses.count <= index {
            addresses.append(signer.newAddress())
        }
        return addresses[index]
    }

    /// Keeps how far the wallet has got: the addresses that have been paid, and the one after
    /// them. A start of the app makes that many again, so it shows the same unused address.
    private func rememberAddressCount() {
        let count = (used.max() ?? -1) + 2
        if count > defaults.integer(forKey: Self.addressCountKey) {
            defaults.set(count, forKey: Self.addressCountKey)
        }
    }

    private func scriptIndex() -> [Data: Int] {
        Dictionary(
            addresses.enumerated().map { ($0.element.scriptPubkey, $0.offset) },
            uniquingKeysWith: { first, _ in first }
        )
    }

    private func budget(
        coin: ShrincsnetCoin,
        leaf: ShrincsnetLeaf
    ) throws -> (signatureBytes: UInt64, satisfactionWeight: UInt64) {
        switch leaf {
        case .p521:
            return (0, coin.address.p521SatisfactionWeight)
        case .shrincs:
            let budget = try signer.shrincsBudget(address: coin.address.address)
            return (budget.signatureBytes, budget.satisfactionWeight)
        }
    }

    private func sign(_ psbt: Psbt, _ built: Built) throws -> SignedSpend {
        let address = built.coin.address.address
        do {
            switch built.leaf {
            case .p521:
                return try signer.signP521(psbt: psbt.serialize(), address: address)
            case .shrincs:
                return try signer.signShrincs(
                    psbt: psbt.serialize(),
                    address: address,
                    signatureBytes: built.signatureBytes
                )
            }
        } catch ShrincsnetSigning.SignerError.Refused(let reason) {
            throw ShrincsnetServiceError.signerRefused(reason)
        }
    }

    /// Every transaction that pays `address` or spends from it, with the number of the
    /// question. The explorer gives a page at a time, and the page that follows a transaction
    /// when asked for it. Past the last transaction it answers with nothing, or with the
    /// first page again, so it is asked until a page holds nothing new.
    private func everyTransaction(of address: SignerAddress) async throws -> Answer {
        let asking = locked {
            asked += 1
            return asked
        }
        var transactions: [ShrincsnetTransaction] = []
        var seen = Set<String>()
        var after: String?
        while true {
            let page = try await shrincsnetClient.addressTransactions(address.address, after)
            let new = page.filter { seen.insert($0.txid).inserted }
            guard let last = page.last, !new.isEmpty else {
                return Answer(asking: asking, transactions: transactions)
            }
            transactions += new
            after = last.txid
        }
    }

    /// Fetches what is still needed to show `answers`, the explorer's answer about each of
    /// the wallet's addresses from the first on, and shows them.
    private func show(_ answers: [Answer]) async throws {
        // The app shows a transaction from BDK's own type, which is made from its bytes.
        let known = locked { Set(rawTransactions.keys) }
        var fetched: [String: Transaction] = [:]
        for txid in Set(answers.flatMap(\.transactions).map(\.txid)).subtracting(known) {
            guard let hex = try await shrincsnetClient.transactionHex(txid) else { continue }
            let transaction = try Transaction(
                transactionBytes: Data(hex.hexStringToByteArray())
            )
            // The bytes must be the transaction that was asked for.
            guard transaction.computeTxid().description == txid else {
                throw ShrincsnetServiceError.wrongTransaction(txid: txid)
            }
            fetched[txid] = transaction
        }
        // The Tripwire is good to know and not needed: without an answer the last one stands.
        let asking = locked {
            asked += 1
            return asked
        }
        let tripped = try? await shrincsnetClient.isTripwireTripped()

        locked {
            rawTransactions.merge(fetched) { known, _ in known }
            // As with an address, the answer to the later question stands.
            if let tripped, asking > tripwireAsking {
                isTripwireTripped = tripped
                tripwireAsking = asking
            }
            // Two questions about an address can be on their way at once. The answer to the
            // later one stands, whichever comes back first. A full scan asks about more
            // addresses than a sync, and what it found about those stands as well.
            for (index, answer) in answers.enumerated() {
                if index == self.answers.count {
                    self.answers.append(answer)
                } else if answer.asking > self.answers[index].asking {
                    self.answers[index] = answer
                }
            }
            // A payment can create a change address while the explorer is answering.
            apply(self.answers.map(\.transactions), of: addresses)
        }
    }

    /// What the explorer answered becomes what the wallet shows.
    private func apply(_ history: [[ShrincsnetTransaction]], of addresses: [SignerAddress]) {
        let scripts = Dictionary(
            addresses.enumerated().map { ($0.element.scriptPubkey, $0.offset) },
            uniquingKeysWith: { first, _ in first }
        )
        let own = Set(addresses.map { Array($0.scriptPubkey).hexString })
        // What a transaction spends and what it pays are read from its bytes, which were
        // checked against its txid. The explorer's account of what it spends only stands in
        // while the bytes are missing. An address's history holds every transaction that
        // spends one of its coins.
        let spent = Set(
            history.joined().flatMap { item in
                rawTransactions[item.txid]?.input().map { Self.key($0.previousOutput) }
                    ?? item.vin.map { "\($0.txid):\($0.vout)" }
            }
        )
        var entries: [String: Entry] = [:]
        var unspent: [Unspent] = []
        var used = Set<Int>()
        for (index, transactions) in history.enumerated() where !transactions.isEmpty {
            used.insert(index)
            for item in transactions where entries[item.txid] == nil {
                guard let transaction = rawTransactions[item.txid] else { continue }
                let chainPosition = Self.chainPosition(item.status)
                // The bytes do not say what the coins a transaction spends were worth. That
                // is the explorer's to say, and it is shown and never signed with.
                let sent = item.vin.compactMap(\.prevout)
                    .filter { own.contains($0.scriptPubkey) }
                    .reduce(0) { $0 + $1.value }
                var received: UInt64 = 0
                for (vout, output) in transaction.output().enumerated() {
                    guard let owner = scripts[output.scriptPubkey.toBytes()] else { continue }
                    // Its own history may still be empty, even if this output is already spent.
                    used.insert(owner)
                    received += output.value.toSat()
                    guard !spent.contains("\(item.txid):\(vout)") else { continue }
                    let coin = ShrincsnetCoin(
                        outpoint: OutPoint(txid: transaction.computeTxid(), vout: UInt32(vout)),
                        txout: output,
                        address: addresses[owner]
                    )
                    unspent.append(
                        Unspent(
                            coin: coin,
                            chainPosition: chainPosition,
                            index: owner,
                            isOwnChange: sent > 0
                        )
                    )
                }
                entries[item.txid] = Entry(
                    transaction: transaction,
                    chainPosition: chainPosition,
                    sent: sent,
                    received: received,
                    fee: item.fee,
                    weight: item.weight
                )
            }
        }
        self.entries = entries
        self.unspent = unspent
        self.used = used
        // A spend their node took stays in view until the explorer lists it. They are shown
        // in the order they were sent. The explorer may list a later one before the one it
        // spends from, so a coin that a listed transaction spends is left out.
        pending.removeAll { entries[$0.txid] != nil }
        for spend in pending {
            show(spend, apartFrom: spent)
        }
        rememberAddressCount()
    }

    /// Shows a spend the explorer does not list: the coin it spends is gone, and the coins it
    /// made are the wallet's, apart from the ones in `spent`.
    private func show(_ spend: Pending, apartFrom spent: Set<String> = []) {
        entries[spend.txid] = spend.entry
        unspent.removeAll { Self.key($0.coin.outpoint) == spend.spent }
        unspent.append(
            contentsOf: spend.created.filter { !spent.contains(Self.key($0.coin.outpoint)) }
        )
        used.formUnion(spend.created.map(\.index))
        rememberAddressCount()
    }

    /// Their node took the spend. The wallet shows it at once, without waiting for the
    /// explorer: the coin is spent, and the change is a coin of the wallet's.
    private func record(_ signed: SignedSpend, _ built: Built) throws {
        let transaction = try Transaction(
            transactionBytes: Data(signed.transaction.hexStringToByteArray())
        )
        let position = ChainPosition.unconfirmed(timestamp: UInt64(Date().timeIntervalSince1970))
        locked {
            self.built[signed.txid] = nil
            // A sync may have seen this spend before the broadcast answer arrived.
            guard entries[signed.txid] == nil else { return }
            let scripts = scriptIndex()
            var created: [Unspent] = []
            for (vout, output) in transaction.output().enumerated() {
                guard let index = scripts[output.scriptPubkey.toBytes()] else { continue }
                let coin = ShrincsnetCoin(
                    outpoint: OutPoint(txid: transaction.computeTxid(), vout: UInt32(vout)),
                    txout: output,
                    address: addresses[index]
                )
                created.append(
                    Unspent(coin: coin, chainPosition: position, index: index, isOwnChange: true)
                )
            }
            let spend = Pending(
                txid: signed.txid,
                entry: Entry(
                    transaction: transaction,
                    chainPosition: position,
                    sent: built.coin.txout.value.toSat(),
                    received: created.reduce(0) { $0 + $1.coin.txout.value.toSat() },
                    fee: signed.fee,
                    weight: transaction.weight()
                ),
                spent: Self.key(built.coin.outpoint),
                created: created
            )
            rawTransactions[signed.txid] = transaction
            pending.append(spend)
            show(spend)
        }
    }

    private static func key(_ outpoint: OutPoint) -> String {
        "\(outpoint.txid.description):\(outpoint.vout)"
    }

    private static func chainPosition(_ status: ShrincsnetTransaction.Status) -> ChainPosition {
        guard status.confirmed,
            let height = status.blockHeight,
            let hash = status.blockHash.flatMap({ try? BlockHash.fromString(hex: $0) })
        else { return .unconfirmed(timestamp: nil) }
        return .confirmed(
            confirmationBlockTime: ConfirmationBlockTime(
                blockId: BlockId(height: height, hash: hash),
                confirmationTime: status.blockTime ?? 0
            ),
            transitively: nil
        )
    }
}
