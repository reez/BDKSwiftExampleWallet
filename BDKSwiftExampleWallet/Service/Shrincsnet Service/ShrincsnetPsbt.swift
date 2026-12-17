//
//  ShrincsnetPsbt.swift
//  BDKSwiftExampleWallet
//
//  Created by Matthew Ramsden on 12/10/26.
//

import BitcoinDevKit
import Foundation
import ShrincsnetSigning

/// BDK's part of a P2MR spend.
enum ShrincsnetPsbt {
    /// A PSBT that pays `amount` to `payTo` from `coin`, with the change going to `change`.
    ///
    /// The coin is not `wallet`'s, so it is added as a foreign coin, with the weight its
    /// signature will have. BDK asks for the previous transaction of any coin that is not
    /// Taproot, and `onlyWitnessUtxo` has it take the previous output alone.
    static func build(
        wallet: Wallet,
        coin: ShrincsnetCoin,
        satisfactionWeight: UInt64,
        payTo: Script,
        amount: UInt64,
        change: SignerAddress,
        feeRate: UInt64
    ) throws -> Psbt {
        let input = Input(
            nonWitnessUtxo: nil,
            witnessUtxo: coin.txout,
            partialSigs: [:],
            sighashType: nil,
            redeemScript: nil,
            witnessScript: nil,
            bip32Derivation: [:],
            finalScriptSig: nil,
            finalScriptWitness: nil,
            ripemd160Preimages: [:],
            sha256Preimages: [:],
            hash160Preimages: [:],
            hash256Preimages: [:],
            tapKeySig: nil,
            tapScriptSigs: [:],
            tapScripts: [:],
            tapKeyOrigins: [:],
            tapInternalKey: nil,
            tapMerkleRoot: nil,
            proprietary: [:],
            unknown: [:]
        )
        return try TxBuilder()
            .addForeignUtxoWithSequence(
                outpoint: coin.outpoint,
                psbtInput: input,
                satisfactionWeight: satisfactionWeight,
                sequence: 0xFFFF_FFFD
            )
            .manuallySelectedOnly()
            .onlyWitnessUtxo()
            .ordering(ordering: .untouched)
            .addRecipient(script: payTo, amount: Amount.fromSat(satoshi: amount))
            .drainTo(script: Script(rawOutputScript: change.scriptPubkey))
            .feeRate(feeRate: try FeeRate.fromSatPerVb(satVb: feeRate))
            .finish(wallet: wallet)
    }

    /// Offline Waystone experiment. No explorer, Tripwire lookup or broadcast.
    /// Ask the signer before building so the fee and signature use the same size.
    static func signOfflineWaystone(
        wallet: Wallet,
        signer: WaystoneOfflineSigner,
        coin: ShrincsnetCoin,
        leaf: ShrincsnetLeaf,
        payTo: Script,
        amount: UInt64,
        change: SignerAddress,
        feeRate: UInt64
    ) throws -> (Psbt, OfflineSpend) {
        let backup: ShrincsBudget?
        switch leaf {
        case .p521:
            backup = nil
        case .shrincs:
            backup = try signer.shrincsBudget(address: coin.address.address)
        }
        let plan = try build(
            wallet: wallet,
            coin: coin,
            satisfactionWeight: backup?.satisfactionWeight ?? coin.address.p521SatisfactionWeight,
            payTo: payTo,
            amount: amount,
            change: change,
            feeRate: feeRate
        )
        let result = try signer.signOffline(
            psbt: plan.serialize(),
            address: coin.address.address,
            backupSignatureBytes: backup?.signatureBytes
        )
        return (plan, result)
    }
}
