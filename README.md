# 🛒 EscrowBazaar

A **decentralized marketplace with escrow and DAO dispute resolution**, built with **Foundry**.

Sellers list items (metadata on IPFS), buyers pay in **ETH, USDC, USDT or DAI**, and the payment waits in escrow until the buyer confirms delivery. If something goes wrong, either side can open a dispute, and a group of arbiters votes on who gets the money.

---

## ✨ Features

- 🧩 **Modular design:** four small contracts, each with one job (listings, money, orchestration, disputes)
- 💰 **Escrow for every order:** funds are locked until delivery is confirmed, a 14-day timeout passes, or a dispute is resolved
- 💵 **ETH + whitelisted stablecoins:** uses OpenZeppelin `SafeERC20`, so real USDT (which doesn't return `bool`) works
- ⚖️ **ArbiterDAO:** disputes are decided by a 75% vote of the arbiters, and funds can only go to the buyer or the seller
- 🛡️ **Protected buyers:** `buy` states the price, token and item the buyer agreed to, so a seller can't change the listing just before the purchase
- 🔐 **Pull payments:** winners withdraw their funds themselves, with checks-effects-interactions against reentrancy
- 🧪 **64 Foundry tests:** end-to-end flows, every revert path, a reentrancy attack, a USDT-style token and fuzz tests

---

## 🏗 Architecture

```
               createListing / updateListing / cancelListing
   seller ─────────────────────────────────────────────►  ListingRegistry
                                                         (listings + IPFS CID)
                                                                ▲ setStatus(Sold)
   buyer ──buy / confirmReceipt / disputeOrder──► Marketplace ──┤
                                                                ▼ lockFunds
                                                             Escrow ◄── autoRelease (anyone, after 14 days)
                                                       (holds ETH / tokens)
                                                                ▲ resolveDispute
   arbiters ───────────────vote──────────────────►  ArbiterDAO ─┘
```

| Contract | Responsibility |
|---|---|
| `ListingRegistry` | Stores listings: seller, price, payment token, IPFS CID, status. Holds no money. |
| `Escrow` | Locks payments per order, tracks status, credits withdrawable balances. |
| `Marketplace` | What users call: `buy`, `confirmReceipt`, `disputeOrder`. Holds no data or money. |
| `ArbiterDAO` | Arbiters vote on disputed orders; when a side reaches the threshold, it resolves the dispute in Escrow. |

---

## 🔄 Order lifecycle

```
 buy()  ──►  Locked ──confirmReceipt()──────────────►  Released  ──►  seller withdraws
               │    └─autoRelease() after 14 days──►  Released
               │
               └─disputeOrder() (buyer or seller)──►  Disputed
                                                         │ ArbiterDAO vote
                                                         ├──► Released (seller wins)
                                                         └──► Refunded (buyer wins) ──► buyer withdraws
```

### ⚖️ Dispute voting

A side wins when it gets **at least 75% of the arbiters' votes** (rounded up):

| Arbiters | 1 | 2 | 3 | 4 | 5 | 6 | 7 | 8 |
|---|---|---|---|---|---|---|---|---|
| Votes needed | 1 | 2 | 3 | 3 | 4 | 5 | 6 | 6 |

Each arbiter votes once per order, only on orders that are in dispute, and only for that order's buyer or seller. If the vote is split, the owner can add arbiters to reach a decision.

Only current arbiters' votes count. If an arbiter is removed and a side now has enough votes, anyone can call `finalize` to finish the dispute.

---

## 🛠 Main functions

| Contract | Function | Who |
|---|---|---|
| ListingRegistry | `createListing(price, token, ipfsCid)` | anyone (becomes the seller) |
| ListingRegistry | `updateListing(id, newPrice, newCid)` / `cancelListing(id)` | seller |
| Marketplace | `buy(listingId, maxPrice, token, ipfsCid)` (send ETH, or approve **Escrow** for tokens first) | buyer |
| Marketplace | `confirmReceipt(orderId)` | buyer |
| Marketplace | `disputeOrder(orderId)` | buyer or seller |
| Escrow | `autoRelease(orderId)` | anyone, 14 days after purchase |
| Escrow | `withdraw(token)` (`address(0)` for ETH) | whoever is owed funds |
| ArbiterDAO | `vote(orderId, winner)` | arbiters |
| ArbiterDAO | `finalize(orderId, winner)` | anyone, once a side has enough votes |
| ArbiterDAO | `addArbiter(addr)` / `removeArbiter(addr)` | owner |

---

## 🚀 Getting started

Install [Foundry](https://book.getfoundry.sh/getting-started/installation), then:

```bash
git clone --recurse-submodules https://github.com/Elmirataghinasab/EscrowBazaar.git
cd EscrowBazaar
forge build
forge test
```

### 📦 Deploy (local or testnet)

`script/deploy.s.sol` deploys test DAI/USDC/USDT, Escrow, ListingRegistry, Marketplace and ArbiterDAO, and wires them together:

```bash
anvil   # in another terminal, for a local chain
forge script script/deploy.s.sol --rpc-url http://127.0.0.1:8545 --private-key <ANVIL_KEY> --broadcast
```

After deploying, add arbiters with `ArbiterDAO.addArbiter(...)` from the deployer account. For a real network, pass the real USDC/USDT/DAI addresses to the `Escrow` constructor instead of deploying test tokens.

---

## 📝 Design notes

- **Owner-managed arbiters:** the ArbiterDAO owner chooses the arbiters. That's a simple v1 trade-off; a next step would be token-based or staked membership.
- **No dispute deadline:** a disputed order stays frozen until the arbiters reach the threshold.
- **Listings can name any token:** buying only works with ETH or one of the three whitelisted stablecoins (`ThisTokenIsNotAllowed` otherwise).

## 📄 License

MIT

## ✨ Author

Built by [Elmira Taghinasab](https://github.com/Elmirataghinasab).
