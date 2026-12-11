//
//  ShrincsnetCoin.swift
//  BDKSwiftExampleWallet
//
//  Created by Matthew Ramsden on 12/10/26.
//

import BitcoinDevKit
import Foundation
import ShrincsnetSigning

/// A coin locked to the signer's keys: where it is, the output itself, and the address it is on.
struct ShrincsnetCoin {
    let outpoint: OutPoint
    let txout: TxOut
    let address: SignerAddress
}
