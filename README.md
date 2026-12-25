# Personal Superposition Token (P$T)

`src/PST.sol:PST` is a transferable ERC-721 with symbol `PST`. Its no-argument constructor requires Sepolia chain ID 11155111. Supply starts at zero. There is no admin, upgrade path, pause, burn, fee collection or ERC-20 component.

## Claim integration

**Only one claim can succeed on this deployment.** The immutable root is a single leaf for the treasury. The first successful claim mints ID 1, Penrose kite. The remaining 27 places cannot be reached with this root. There is no root setter. The alternate-root collection in the tests exists only for verification.

| Read or transaction | Behavior |
| --- | --- |
| `treasury() → address` | `0x4e0fA57Bde726079356537E2F34d671E9F41ADbc` |
| `merkleRoot() → bytes32` | `0x2d28386345be0603e2ca44176202d283b31533202b8070b80db670540dea8bb8` |
| `isAllowed(address,bytes32[]) → bool` | Check membership with an empty array `[]` for the singleton. Membership stays true after claiming. |
| `claimed(address) → bool` | Check whether this address already claimed, even if it transferred the NFT. |
| `totalSupply() → uint256`, `MAX_SUPPLY() → uint256` | Compare minted count to the cap of 28. |
| `claim(bytes32[])` | Send `claim([])` from the eligible account with zero ETH. The sender pays gas. Read the ID from the mint Transfer event. |
| `ownerOf(uint256)`, `tokenURI(uint256)` | Read current holder and Base64 JSON data URI. Both revert for unminted IDs. |
| `royaltyInfo(uint256,uint256) → (address,uint256)` | Any ID returns the treasury and the sale price divided by 50, rounded down. |

Hash the packed 20-byte account once with Keccak-256. For each sibling in leaf-to-root order, concatenate the smaller bytes32 first and the larger second, then hash those 64 bytes. Compare the final hash to the root. Proofs grant one available place in claim order. They reserve no tile. The contract records the claim and increments supply before the receiver callback. Receiver rejection rolls back both writes and the mint.

ERC-2981 royalties are voluntary marketplace payments of 2%. Claims and ordinary transfers collect nothing. Standard ERC-721 approvals and safe transfers apply. ERC-165 advertises ERC-721, metadata, ERC-2981 and ERC-4906. Both metadata events are in the ABI. A change of holder emits `MetadataUpdate(id)` so clients can refresh `holder_address`.

## Tile data

The [specification, sections 2 and 7](https://pds.ein.place/drop/launch-20261223/pst-spec.md) supplies the labels and schema. The [launch page](https://pds.ein.place/drop/launch-20261223/) describes the 28-piece genesis line. This Sepolia build follows the item’s fixed singleton root and zero premint. The broader group allocation and wallet features in the specification are outside this build.

IDs 1–5 correspond to `aperiodic-01` through `aperiodic-05` in order, with Penrose kite, Penrose dart, Pinwheel, ein-monotile (the hat) and loop-tile. IDs 6–28 correspond to `eintile-02` through `eintile-24`. The published label fills both `name` and `tile`, with the canonical identifier in `tile_id`. Neither source provides expanded word lists or per-piece routes. The `words` array is empty for shapes and contains the published eintile label for each word piece. No route is inferred. The current owner supplies `holder_address` and `bound_key` remains JSON null. Both `place_value` and `$PLACE` are numeric 1, independent of market price or any other token.

## Offline checks

With Foundry and solc 0.8.26 available locally, run from the project root.

```sh
forge build --offline --sizes
forge test --offline
forge test --offline --fuzz-seed 0x1234 --fuzz-runs 1024
forge fmt --check
```

The ABI is committed at [`docs/abi/PST.json`](docs/abi/PST.json): 21 functions, 5 events, 13 errors and the no-argument nonpayable constructor. It is the output of `forge inspect src/PST.sol:PST abi --json` and equals the `abi` field of `out/PST.sol/PST.json` after a build. Regenerate it with that command whenever `src/PST.sol` changes.

The 13 tests in `test/PST.t.sol` cover the production singleton, transfers, callback behavior, interface IDs, metadata, royalty extremes and an alternate 32-leaf tree through sellout. The 16 tests in `test/PSTLaunch.t.sol` cover what the launch adds: CREATE2 deployment from a factory on Sepolia and its failure on other chains, the forbidden-opcode walk over the runtime, the selectors and topics the ABI file documents, a receiver callback that claims for a second account, refuses, or forwards the token mid-mint, the cap under reentry, exact `MetadataUpdate` counts on mint, self-transfer and every kind of holder change, uneven trees with proofs of different lengths, and a stateful invariant that `totalSupply()` equals the number of addresses that claimed and the number of minted IDs. PST measured 7,104 runtime bytes and 7,719 initcode bytes. Slither reported zero high findings. Its medium warning at `lib/openzeppelin-contracts/contracts/utils/Base64.sol:55` concerns intentional padded encoding length. Every three input bytes require four output characters, including a final partial group, hence four times the rounded-up group count.

## Launch

The launch is contracts-only (`evm_contracts`) on Sepolia 11155111 and deploys one contract, `PST`, with no constructor arguments. There is no launch token, pool or distributor. [ADAPTATION.md](ADAPTATION.md) lists what the launch changed and why.

- The factory creates `PST` by CREATE2 and makes no later call. The constructor takes nothing, sends nothing, calls no other contract and assigns no role, so the factory and the launch wallet end with no privilege, token or allowlist place. There is no owner to hand over.
- The constructor reverts with `WrongChain()` on every chain except 11155111. A rehearsal or deployment run with any other chain ID fails at creation. The guard runs only in the constructor.
- The only address that can claim is the treasury `0x4e0fA57Bde726079356537E2F34d671E9F41ADbc`. The claim is free apart from gas, so that account needs Sepolia ETH before it can send `claim([])`. A claim page should show an eligible account with no balance as eligible but unfunded, not as a failed claim.
- If the claiming account runs code (a wallet contract or an EIP-7702 delegation), that code must accept ERC-721 safe transfers or the claim reverts with `ERC721InvalidReceiver` and nothing is recorded.

## Credits

- [Launch 419, AllowlistClaim](https://github.com/identity-md-launches/launch-419-allowlist-claim-small-value-free/blob/HEAD/src/AllowlistClaim.sol) supplied the packed leaf and sorted pair convention. PST uses a Solidity mapping for claim state.
- [Launch 3253, GodsOfIMDInhabitants](https://github.com/identity-md-launches/launch-3253-launch-gods-imd-contracts/blob/HEAD/src/GodsOfIMDInhabitants.sol) informed ERC-721, ERC-4906 and ERC-2981 composition. PST implements the immutable royalty quote directly.
- [OpenZeppelin Contracts 5.2.0](https://github.com/OpenZeppelin/openzeppelin-contracts/tree/v5.2.0) is vendored under `lib/openzeppelin-contracts/` with its MIT license. Strings and Math retain only the required formatting and decimal logarithm functions. Retained function bodies are unchanged.
