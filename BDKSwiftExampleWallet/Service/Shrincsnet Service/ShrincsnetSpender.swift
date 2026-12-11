//
//  ShrincsnetSpender.swift
//  BDKSwiftExampleWallet
//
//  Created by Matthew Ramsden on 12/10/26.
//

import BitcoinDevKit
import Foundation
import ShrincsnetSigning

/// DEMOWARE, never for real funds. The two halves of a post-quantum spend on shrincsnet:
/// BDK builds the payment, and a signer of its own signs it.
///
/// The signer holds a P-521 key and a SHRINCS key for each address. BDK knows neither kind, so
/// the coin is handed to it as a foreign coin, with the weight its signature will have. The
/// signer's keys and its count of used SHRINCS keys live in memory, as long as this does.
actor ShrincsnetSpender {
    private let signer: ShrincsnetSigner
    private let wallet: Wallet
    private let payTo: Script

    /// `seed` is 32 bytes. Every key of the signer follows from it.
    init(seed: Data) throws {
        // Made once and gone with the run, so it can count its SHRINCS signatures.
        self.signer = try ShrincsnetSigner(seed: seed, policy: .stateful)
        // An ordinary BDK wallet with no coins of its own, used to build the payment and to
        // have an address to pay. Its keys are thrown away with it.
        let key = DescriptorSecretKey(
            networkKind: .test,
            mnemonic: Mnemonic(wordCount: .words12),
            password: nil
        )
        self.wallet = try Wallet(
            descriptor: Descriptor.newBip84(
                secretKey: key,
                keychainKind: .external,
                networkKind: .test
            ),
            changeDescriptor: Descriptor.newBip84(
                secretKey: key,
                keychainKind: .internal,
                networkKind: .test
            ),
            network: .signet,
            persister: Persister.newInMemory()
        )
        self.payTo = wallet.peekAddress(keychain: .external, index: 0).address.scriptPubkey()
    }

    func newAddress() -> SignerAddress {
        signer.newAddress()
    }

    /// The output of a transaction, given as hex, that pays `address`.
    func coin(paidBy transactionHex: String, to address: SignerAddress) throws -> ShrincsnetCoin? {
        let transaction = try Transaction(
            transactionBytes: Data(transactionHex.hexStringToByteArray())
        )
        let outputs = transaction.output()
        guard
            let vout = outputs.firstIndex(where: {
                $0.scriptPubkey.toBytes() == address.scriptPubkey
            })
        else { return nil }
        return ShrincsnetCoin(
            outpoint: OutPoint(txid: transaction.computeTxid(), vout: UInt32(vout)),
            txout: outputs[vout],
            address: address
        )
    }

    /// Pays `amount` from `coin` through its P-521 leaf. The change goes to `change`.
    func spendP521(
        coin: ShrincsnetCoin,
        amount: UInt64,
        change: SignerAddress,
        feeRate: UInt64
    ) throws -> SignedSpend {
        let psbt = try build(
            coin: coin,
            satisfactionWeight: coin.address.p521SatisfactionWeight,
            amount: amount,
            change: change,
            feeRate: feeRate
        )
        return try signer.signP521(psbt: psbt.serialize(), address: coin.address.address)
    }

    /// Pays `amount` from `coin` through its SHRINCS leaf. A SHRINCS signature grows with every
    /// use of the key, so the signer is asked for its size before BDK sets the fee.
    func spendShrincs(
        coin: ShrincsnetCoin,
        amount: UInt64,
        change: SignerAddress,
        feeRate: UInt64
    ) throws -> SignedSpend {
        let budget = try signer.shrincsBudget(address: coin.address.address)
        let psbt = try build(
            coin: coin,
            satisfactionWeight: budget.satisfactionWeight,
            amount: amount,
            change: change,
            feeRate: feeRate
        )
        return try signer.signShrincs(
            psbt: psbt.serialize(),
            address: coin.address.address,
            signatureBytes: budget.signatureBytes
        )
    }

    /// The sizes of the spend's witness items, and its virtual size.
    func measure(_ spend: SignedSpend) throws -> (witness: [Int], vsize: UInt64) {
        let transaction = try Transaction(
            transactionBytes: Data(spend.transaction.hexStringToByteArray())
        )
        return (transaction.input().first?.witness.map(\.count) ?? [], transaction.vsize())
    }

    /// The spend with one bit of its signature changed, which a node must refuse.
    func withOneSignatureBitChanged(_ spend: SignedSpend) throws -> String {
        var bytes = Data(spend.transaction.hexStringToByteArray())
        let transaction = try Transaction(transactionBytes: bytes)
        guard let signature = transaction.input().first?.witness.first,
            let range = bytes.range(of: signature),
            signature.count > 100
        else { throw ShrincsnetServiceError.malformedTransaction }
        bytes[range.lowerBound + 100] ^= 1
        return Array(bytes).hexString
    }

    private func build(
        coin: ShrincsnetCoin,
        satisfactionWeight: UInt64,
        amount: UInt64,
        change: SignerAddress,
        feeRate: UInt64
    ) throws -> Psbt {
        try ShrincsnetPsbt.build(
            wallet: wallet,
            coin: coin,
            satisfactionWeight: satisfactionWeight,
            payTo: payTo,
            amount: amount,
            change: change,
            feeRate: feeRate
        )
    }
}
