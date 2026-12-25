# Adaptation for launch

Launch kind `evm_contracts` on Sepolia (chain ID 11155111). The launch deploys one contract, `src/PST.sol:PST`, with no constructor arguments. There is no launch token, pool or distributor, and none was added.

## Result in one paragraph

`src/PST.sol` is unchanged: it already met every rule of this launch kind, and no audit finding called for a source change. The adaptation adds the committed ABI export, the regression tests the audit found missing, and the documentation of the launch preconditions. `foundry.toml`, `lib/` and the existing tests in `test/PST.t.sol` are untouched. No `launch.json` was written; that belongs to the manifest step.

## Changes

| File | Change | Required by |
| --- | --- | --- |
| `docs/abi/PST.json` (new) | ABI of `src/PST.sol:PST`, written by `forge inspect src/PST.sol:PST abi --json`. 40 entries: 21 functions, 5 events, 13 errors and the constructor. Compared against the `abi` field of the build artifact and equal. | Audit finding 74c657bf (no committed ABI). The contract stage owes `docs/abi/<Contract>.json`. |
| `test/PSTLaunch.t.sol` (new) | 16 tests, listed below. | Audit finding 0fb47715 (untested edges), audit finding 679e7ecf (chain guard at factory deployment), and the rule that every change is tested. |
| `README.md` | The ABI paragraph names `docs/abi/PST.json` instead of the untracked build artifact and describes both test files. A new "Launch" section records the factory deployment, the chain precondition, the funding precondition for the only claimant and the receiver requirement. | Audit findings 74c657bf, 679e7ecf and 07158c77. |
| `ADAPTATION.md` (new) | This file. | Acceptance criteria. |

### Tests added in `test/PSTLaunch.t.sol`

The project vendors no forge-std, so the file declares the few cheatcodes it uses, the same way `test/PST.t.sol` does.

| Test | What it pins |
| --- | --- |
| `testFactoryCreate2DeploymentIsCompleteAndOwnerless` | A factory creates `PST` by CREATE2 from `type(PST).creationCode` on chain 11155111. The address matches the CREATE2 prediction, the runtime is within EIP-170, treasury, root, cap and supply are as specified, the factory and `tx.origin` hold nothing and are not allowlisted, `owner()`, `admin()` and `paused()` do not exist, and the claim works with no initialization call. |
| `testFactoryCreate2DeploymentFailsOffSepolia`, `testFuzzChainGuard` | Creation returns the zero address through the factory and reverts `WrongChain()` directly on chains 1, 56, 4663, 8453, 11155110, 11155112 and any fuzzed chain ID other than 11155111. |
| `testRuntimeHasNoForbiddenOpcodes` | The same reachable-opcode walk as the launch's protected floor: no DELEGATECALL, CALLCODE or SELFDESTRUCT. |
| `testAbiSurfaceMatchesDocumentedSelectors` | The selectors, event topics and custom errors that `docs/abi/PST.json` documents for the claim site, for example `claim(bytes32[])` = `0xb391c508`. |
| `testMintEmitsNoMetadataUpdate`, `testSelfTransferEmitsNoMetadataUpdate`, `testEveryHolderChangeEmitsExactlyOneMetadataUpdate` | `MetadataUpdate` is counted from recorded logs: zero on mint, zero on a self-transfer, zero on approvals, exactly one on `transferFrom`, both `safeTransferFrom` forms, an approved spender and an operator. |
| `testReceiverCallbackClaimsForSecondAccount` | Account A's mint callback has allowlisted account B claim. A owns ID 1, B owns ID 2, supply is 2, both are marked claimed and neither can replay. |
| `testNestedRefusalRollsBackBothClaims`, `testCaughtNestedRefusalKeepsOuterClaimAndFreesInnerPlace` | An inner refusal that bubbles rolls back both claims. One that the outer callback catches rolls back only the inner claim, whose account can claim later. |
| `testCallbackForwardsTokenDuringMint` | The callback transfers the token away before the mint returns: one `MetadataUpdate`, the new holder in `tokenURI`, the claim stays spent. |
| `testNestedClaimAtCapIsSoldOut` | The 28th claimant's callback cannot mint a 29th for another allowlisted account. |
| `testUnevenThreeLeafTree`, `testFuzzUnevenTreeProofs` | A hand-built three-leaf tree with proofs of length 1 and 2, then trees of 1 to 41 leaves where an odd node is promoted. The right proof passes. An outsider, an extra sibling, a missing sibling and a bent sibling all fail. |
| `invariant_supplyEqualsClaimedAccountsAndMintedIds` | A handler drives valid and invalid claims and four kinds of transfer for 31 allowlisted accounts. At every step `totalSupply()` equals the number of addresses that claimed, the number of minted IDs and the sum of balances, IDs 0 and above the supply do not exist, and the contract holds no ether. 48 runs of 128 calls, set inline, so the suite stays at a few seconds. Runs reach the cap of 28. |

## Launch rules checked against the source

| Rule | `src/PST.sol` as it arrived | Change |
| --- | --- | --- |
| Fully configured in a nonpayable constructor the factory can call, at most 16 static arguments | `PST()` takes no arguments and is nonpayable. Treasury and root are immutables set in the source. | None |
| The constructor must not call another contract or need an address to have code | It reads `block.chainid` and writes immutables and the name and symbol. | None |
| No owner or admin given to `msg.sender` or `tx.origin` | There is no owner, admin or role. The brief asks for none, so `$owner` is not used. The treasury is the fixed address from the brief. | None |
| No launch token for a contracts-only launch | The project has no ERC-20. | None added |
| No minting after launch by a privileged party, pausing, freezing, blacklisting or seizing | The only mint is the allowlisted free claim the brief requires, capped at 28. Nothing pauses, freezes or seizes. | None |
| No DELEGATECALL, CALLCODE, SELFDESTRUCT, proxy or upgrade path | None present in source or in the reachable runtime. | None |
| Library functions stay internal so the bytecode links | `Base64`, `Strings` and `Math` are internal. The bytecode has no link references. | None |
| Contract name is a Solidity identifier of at most 32 characters | `PST` | None |
| Patterns Slither rejects | `abi.encodePacked` takes one static address. `transferFrom` is the ERC-721 holder path. No initializer, assembly shift or uninitialized storage pointer in the project source. | None |
| Running short of gas must revert, never skip work | `claim` has no `gasleft()` check or fixed gas forward. A receiver callback that fails, including for lack of gas, reverts the whole claim through OpenZeppelin's `checkOnERC721Received`. | None |

## Audit findings

| Finding | Reproduced | Action |
| --- | --- | --- |
| 74c657bf, low: no committed ABI export | Yes. `git ls-files docs` printed nothing and the README pointed at `out/PST.sol/PST.json`. | Fixed: `docs/abi/PST.json` added, README updated, selectors pinned by a test. |
| 0fb47715, low: reentry and metadata-event edges untested | Yes. On a copy of the tree, changing `src/PST.sol:58` to `if (from != to)` and separately to `if (from != address(0))` left the shipped suite at 13 passed, 0 failed. No behavioural defect was found. | Fixed with tests. The first mutant now fails 4 tests and the second fails 2. A third mutant that moves the `claimed` and `totalSupply` writes after `_safeMint` fails 5 of the new tests. |
| fdbe5e88, info: no forge-std in the tree | Yes. A scratch file importing `forge-std/Test.sol` fails with `Source "forge-std/Test.sol" not found`. | Not changed, on purpose. Vendoring it means writing under `lib/`, which is protected for this task, and the project's own tests do not need it. The protected `Owners.protected.t.sol` imports `../../floor/OwnerChecks.sol`, which is also not part of this tree, so the floor harness brings its own support files. Where the protected tests get forge-std is a question for the service side. |
| 679e7ecf, info: constructor reverts off chain 11155111 | Yes. The supplied `Contracts.protected.t.sol` was run in `test/scratch/` with a temporary forge-std and this build's creation code. With `IMD_PROJECT_CHAIN_ID=11155111` it passed. With `IMD_PROJECT_CHAIN_ID=1` `setUp` failed with `application 0 constructor failed`. | The guard is kept, as the brief requires. Tests added for factory deployment on and off Sepolia. README states the precondition. The rehearsal and the deployer must both run with chain ID 11155111. |
| 07158c77, info: the only claimant is unfunded on Sepolia | Yes. `cast keccak` of the packed treasury address equals `merkleRoot`. Read on Sepolia on 2026-12-25 (https://ethereum-sepolia-rpc.publicnode.com): code `0x`, nonce 0, balance 0. | No source change: this is a release precondition for whoever holds the treasury key. README states it, with the receiver requirement for an account that runs code. |

## Not done here

- `launch.json` is the manifest step's. For that step: one entry, contract `PST`, `constructorArgs` empty.
- Nothing was deployed, broadcast or signed.
- Slither is not installed on this machine and was not run. The Slither statement in the README is the project's own from before this work.
- `Owners.protected.t.sol` could not be run locally because `floor/OwnerChecks.sol` was not supplied. `PST` has no owner or admin function for it to find.

## Checks run

- `forge build --offline --sizes`: `PST` is 7,104 runtime bytes and 7,719 initcode bytes, unchanged.
- `forge test --offline` with `FOUNDRY_FUZZ_SEED=0xeb8f4d5f89d58c495d32e09c6f9dcd6f53aa6d686a2488daad5278f1f5413c45`: 29 tests passed, 0 failed (13 existing, 16 new).
- `forge fmt --check`: clean.
