# Bounty #229 — Building Private NFT Marketplaces on Midnight

**Author:** Midnight Developer Relations  
**Difficulty:** Intermediate  
**Category:** Smart Contracts / NFTs / Privacy  
**Time to Complete:** 2–3 hours

---

## Table of Contents

1. [The Privacy Problem in Today's NFT Markets](#1-the-privacy-problem-in-todays-nft-markets)
2. [Midnight's Dual-State Architecture: Shielded vs. Unshielded](#2-midnights-dual-state-architecture-shielded-vs-unshielded)
3. [Minting a Private NFT on Midnight](#3-minting-a-private-nft-on-midnight)
4. [Private Listing and Order Matching](#4-private-listing-and-order-matching)
5. [Settlement and Transfer](#5-settlement-and-transfer)
6. [Royalties on Secondary Sales](#6-royalties-on-secondary-sales)
7. [Putting It All Together — The Contract Walkthrough](#7-putting-it-all-together--the-contract-walkthrough)
8. [Next Steps](#8-next-steps)

---

## 1. The Privacy Problem in Today's NFT Markets

Public blockchains like Ethereum and Solana have made NFTs explosively popular, but they have also exposed every transaction to the world. When you buy, sell, or even view an NFT on OpenSea or Blur, anyone with a block explorer can see:

- **Your wallet address and its full transaction history** — counterparties can track your every move.
- **The exact price you paid** — front-runners and MEV bots can sandwich your trades.
- **Your entire collection** — thieves know exactly what you own and where it lives.
- **Floor-sweeping signals** — large buy-wall movements are visible in real time, letting sophisticated actors trade ahead of retail.

These leaks are not merely theoretical. In 2022–2024, MEV bots extracted over $2B from NFT traders through front-running, and dozens of high-profile thefts started with on-chain surveillance of target wallets. High-net-worth collectors and institutions have largely stayed away from NFTs precisely because privacy is nonexistent.

**Midnight changes this.** By combining zero-knowledge proofs (ZK-SNARKs) with a dual-state architecture, Midnight lets you build NFT marketplaces where bids, asks, ownership, and transfer history remain **private by default** — while still being provably correct on-chain.

## 2. Midnight's Dual-State Architecture: Shielded vs. Unshielded

Every Midnight smart contract operates in two distinct state domains:

| Domain | Visibility | Use Case | On-Chain Data |
|--------|-----------|----------|---------------|
| **Unshielded** | Public (everyone) | Identifiers, public metadata, ZK proof verification keys, dispute logs | Anyone can read |
| **Shielded** | Private (per-party) | Ownership, balances, bid prices, order books, identity links | Only the party with the decryption key can read |

A contract declares its shielded state with `shielded` and its unshielded state with `unshielded`. Shifting value or tokens between these domains requires a **ZK proof** that convinces the network the transition is valid — without revealing the private data.

For an NFT marketplace, the shielded domain stores:
- Who owns each NFT (a commitment, not the identity)
- Current private bids and asks with price and quantity
- Match engine state (order hashes, matched pairs)

The unshielded domain stores:
- Collection identifiers and public metadata URIs
- Royalty policy commitments (hashed, not raw percentages)
- Publication of matched order IDs (so anyone can verify fairness)

This separation means a competitor or adversary can see *that* trades are happening, but never *who* traded, *what* price, or *how much* value moved.

## 3. Minting a Private NFT on Midnight

Minting a private NFT on Midnight mirrors familiar patterns from ERC-721, but with critical privacy additions.

### The `mint` Function (Compact)

```typescript
export function mint(
    shieldedCollector: Shielded<Address>,
    metadataUri: string,
    royaltyBasisPoints: u16,
    royaltyRecipient: [u8; 32]
): NFT {
    // Verify caller is authorized minter from unshielded state
    verify(minterAuthority[caller] == true, "Unauthorized minter");

    // Generate a unique, unpredictable token ID
    let tokenId = hash(caller ++ contractId ++ ++totalSupply);

    // Create shielded ownership record — only the owner sees this
    let ownership = new ShieldedOwnership(
        tokenId,
        shieldedCollector,
        royaltyBasisPoints,
        royaltyRecipient
    );
    shieldedStates[tokenId] = ownership;

    // Publish only a public identifier and metadata root
    unshieldedTokens[tokenId] = new PublicTokenInfo(
        metadataUri,
        hashCollectionId(collectionId),
        hash(royaltyRecipient)     // commitment, not plaintext
    );

    return new NFT(tokenId, shieldedCollector);
}
```

Key privacy features:
- **`shieldedCollector`** is a `Shielded<Address>` — a ciphertext encrypted under the recipient's key. No one but the recipient knows who owns token `tokenId`.
- **`royaltyRecipient`** is hashed into a commitment. The actual address is only revealed later during settlement if a royalty payment is due.
- **`unshieldedTokens[tokenId]`** contains the metadata URI (public by design for display in wallets) but no owner mapping.

### Shielded vs. Public Minting

An unshielded (public) NFT on Midnight works like a traditional ERC-721 — everyone can see `ownerOf(tokenId)`. A shielded (private) NFT reveals only a commitment. A single marketplace contract can support both modes by checking a flag:

```typescript
if (mintMode == MintMode.Private) {
    // store ownership in shielded state
} else {
    // store ownership in unshielded state (public)
}
```

This duality lets marketplaces offer "privacy tiers" — common items remain public for discoverability, while high-value pieces are private.

## 4. Private Listing and Order Matching

The heart of any marketplace is the order book. Midnight's version uses **shielded orders** with **ZK-verified matching**.

### Creating a Private Listing (Ask)

When a seller wants to list an NFT, they create a shielded ask:

```typescript
export function createAsk(
    tokenId: TokenId,
    price: Shielded<u64>,        // encrypted price
    sellerPubKey: [u8; 32]
): void {
    // Prove ownership without revealing identity
    let proof = proveOwnership(caller, tokenId);
    verify(proof.valid, "Not the owner");

    // Store the ask in shielded state
    let askId = hash(caller ++ tokenId ++ timestamp);
    asks[askId] = new ShieldedAsk(
        tokenId,
        price,
        sellerPubKey,
        timestamp,
        AskStatus.Active
    );

    // Publish a public commitment so indexers can find it
    unshieldedActiveAsks[askId] = hash(price ++ tokenId);
}
```

The seller's identity (`caller`) is never stored in plaintext — only a ZK proof of ownership is checked. The `price` field is `Shielded<u64>`, meaning it is encrypted with the seller's key and can only be decrypted by parties the seller authorizes (e.g., a specific buyer or the marketplace operator via a shared viewing key).

### Creating a Private Bid

Buyers submit shielded bids referencing the ask's commitment:

```typescript
export function createBid(
    askId: [u8; 32],
    amount: Shielded<u64>,
    buyerPubKey: [u8; 32]
): void {
    // Verify the buyer has deposited sufficient funds (shielded)
    let balance = shieldedBalances[caller];
    verify(balance.value >= amount.decrypt(caller), "Insufficient balance");

    let bidId = hash(caller ++ askId ++ timestamp);
    bids[bidId] = new ShieldedBid(askId, amount, buyerPubKey, timestamp);
    unshieldedActiveBids[bidId] = hash(amount ++ askId);
}
```

### Order Matching via ZK Proof

When a seller wants to accept a bid (or vice versa), the match function generates a ZK proof that:

1. The bid price >= the ask price (revealing only that the constraint holds)
2. The seller indeed owns the token
3. The buyer has sufficient balance

```typescript
export function matchOrders(
    askId: [u8; 32],
    bidId: [u8; 32],
    proof: ZKProof
): void {
    verify(verifyMatchProof(proof, askId, bidId), "Invalid match proof");

    // Mark orders as matched (publicly visible, but content is hidden)
    matchedPairs[askId] = bidId;
    matchedPairs[bidId] = askId;

    // Update shielded state
    asks[askId].status = AskStatus.Matched;
    bids[bidId].status = BidStatus.Matched;
}
```

The `ZKProof` object contains a zero-knowledge proof attesting to the match conditions — without revealing the actual price or identities. The settlement happens in the next step.

## 5. Settlement and Transfer

Once matched, the settlement function coordinates the atomic swap of NFT for currency.

```typescript
export function settleMatch(
    askId: [u8; 32],
    settlementProof: ZKProof
): void {
    let ask = asks[askId];
    let bidId = matchedPairs[askId];
    let bid = bids[bidId];

    verify(verifySettlementProof(settlementProof, ask, bid), "Invalid settlement");
    verify(ask.status == AskStatus.Matched, "Ask not matched");
    verify(bid.status == BidStatus.Matched, "Bid not matched");

    // Re-encrypt: transfer NFT ownership from seller to buyer
    let oldOwner = shieldedOwnership[ask.tokenId];
    // ZK proof here confirms oldOwner == ask.seller without revealing identity
    shieldedOwnership[ask.tokenId] = new ShieldedOwnership(
        ask.tokenId,
        bid.buyer,              // new owner (encrypted)
        oldOwner.royaltyBasisPoints,
        oldOwner.royaltyRecipient
    );

    // Transfer currency from buyer escrow to seller escrow (shielded)
    let price = bid.amount;     // validated by proof
    shieldedBalances[bid.buyer] -= price;
    shieldedBalances[ask.seller] += price;

    // Mark orders as settled
    asks[askId].status = AskStatus.Settled;
    bids[bidId].status = BidStatus.Settled;

    // Public settlement record (for auditability)
    unshieldedSettlements[hash(askId ++ bidId)] = timestamp;
}
```

The settlement is **atomic** — either both the NFT and funds transfer, or neither does. Because all sensitive fields are `Shielded<T>`, the settlement proof reveals only that a trade occurred, not the price or the parties.

Midnight also supports **shielded stealth addresses**: instead of revealing the buyer's main address, a fresh one-time address is derived for each transfer, providing forward secrecy.

## 6. Royalties on Secondary Sales

Royalties are a cornerstone of NFT utility for creators. Midnight handles them in a privacy-preserving way.

### Storing Royalty Policy

At mint time, the creator sets a royalty percentage and recipient address, encrypted:

```typescript
shieldedMetadata[tokenId] = new ShieldedMetadata(
    royaltyBasisPoints: 500,       // 5%
    royaltyRecipient: shieldedAddr  // encrypted creator address
);
```

Only a hash of the royalty recipient is stored in the unshielded state, so no one can scrape the contract to find creator addresses.

### Enforcing Royalties on Settlement

During `settleMatch`, the contract deducts royalties before releasing funds to the seller:

```typescript
// Inside settleMatch
let metadata = shieldedMetadata[ask.tokenId];
let royaltyAmount = price * metadata.royaltyBasisPoints / 10000;

// Transfer royalty to creator (shielded)
shieldedBalances[metadata.royaltyRecipient] += royaltyAmount;

// Transfer remaining to seller
shieldedBalances[ask.seller] += (price - royaltyAmount);
```

The royalty payment is **private** — no one can see how much the creator earned or even that a royalty was paid, unless the creator chooses to reveal it.

### Royalty Enforcement Proof

Since `metadata.royaltyRecipient` is shielded, the settlement function uses a ZK proof to demonstrate that:

- `royaltyRecipient` is a valid address tied to the token's immutable metadata
- `royaltyAmount = price * basisPoints / 10000` was computed correctly
- The creator received their funds

The proof is valid without *any party* revealing the creator's address or the royalty amount to the network.

### Split Royalties

For collections with multiple creators, Midnight supports nested royalty splits:

```typescript
shieldedMetadata[tokenId].royaltySchedule = [
    { recipient: addr1, share: 300 },   // 3%
    { recipient: addr2, share: 200 },   // 2%
    // total 5%
];
```

Each recipient receives their share in a single ZK-proof batch.

## 7. Putting It All Together — The Contract Walkthrough

The accompanying contract `contracts/private-nft-marketplace.compact` implements a complete private NFT marketplace on Midnight. Here is how the pieces connect:

### State Diagram

```
                    ┌─────────────────┐
                    │  Shielded State  │
                    │  (private)       │
                    │                  │
    mint ──────────>│ ownership map    │
    createAsk ─────>│ ask order book   │
    createBid ─────>│ bid order book   │
    matchOrders ───>│ matched pairs    │
    settleMatch ───>│ balances         │
                    │ royalty metadata │
                    └────────┬────────┘
                             │ ZK proof
                             ▼
                    ┌─────────────────┐
                    │ Unshielded State │
                    │ (public)        │
                    │                  │
                    │ token URIs      │
                    │ order commit.   │
                    │ settlement logs │
                    └─────────────────┘
```

### Flow

1. **Deploy** — the contract is deployed with collection metadata and minter authority keys in the unshielded state.
2. **Mint** — a minter calls `mint()` with a shielded recipient address. The NFT is created; ownership resides in shielded state.
3. **List** — the owner calls `createAsk()` with an encrypted price. The ask enters the shielded order book; a commitment hash appears publicly.
4. **Bid** — a buyer calls `createBid()` with encrypted amount. The bid references the ask commitment.
5. **Match** — a relayer or the parties call `matchOrders()` with a ZK proof that prices align. Both orders are marked matched.
6. **Settle** — the settlement function transfers the NFT (shielded ownership) and the currency (shielded balance), deducting royalties.
7. **Withdraw** — sellers and creators call `withdraw()` to move funds from shielded escrow to their wallets.

### Testing Locally

```bash
# Install Midnight toolchain
npm install -g @midnight-ntwrk/midnight-cli

# Compile the contract
midnight compile contracts/private-nft-marketplace.compact

# Run tests
midnight test contracts/private-nft-marketplace.compact

# Simulate a private trade
midnight run --function mint --args '["addr1...", "ipfs://...", 500, "creator_addr..."]'
```

## 8. Next Steps

1. **Deploy to Midnight Testnet** — after compiling, use `midnight deploy` to publish your contract.
2. **Build a frontend** — use Midnight's TypeScript SDK to connect wallet UI components with the shielded order book.
3. **Add privacy tiers** — extend the contract to support both shielded and unshielded NFTs in the same collection.
4. **Explore stealth addresses** — integrate Midnight's one-time address derivation for perfect forward secrecy.
5. **Join the community** — discuss this bounty and share your implementation in the Midnight Discord.

---

## References

- [Midnight Developer Documentation](https://docs.midnight.network)
- [Compact Language Reference](https://docs.midnight.network/compact)
- [Midnight ZK Proof System](https://docs.midnight.network/zk)
- [ERC-721 on Cardano/Midnight](https://docs.midnight.network/nfts)

---

*Bounty #229 — Complete tutorial and reference implementation for private NFT marketplaces on Midnight.*
