// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {PST, PSTCore} from "../src/PST.sol";
import {Fixture, TestCollection} from "./PST.t.sol";
import {IERC721Receiver} from "@openzeppelin/contracts/token/ERC721/IERC721Receiver.sol";
import {IERC721} from "@openzeppelin/contracts/token/ERC721/IERC721.sol";
import {IERC2981} from "@openzeppelin/contracts/interfaces/IERC2981.sol";
import {IERC4906} from "@openzeppelin/contracts/interfaces/IERC4906.sol";

// Launch adaptation coverage: factory deployment, the pinned ABI surface, receiver reentry across
// accounts, MetadataUpdate counts, uneven trees and the supply invariant. The project vendors no
// forge-std, so the cheatcodes used here are declared locally like the ones in PST.t.sol.

interface Cheats {
    struct Log {
        bytes32[] topics;
        bytes data;
        address emitter;
    }

    function prank(address) external;
    function recordLogs() external;
    function getRecordedLogs() external returns (Log[] memory);
}

abstract contract LogReader {
    Cheats internal constant cheats = Cheats(address(uint160(uint256(keccak256("hevm cheat code")))));
    bytes32 internal constant TRANSFER_TOPIC = keccak256("Transfer(address,address,uint256)");
    bytes32 internal constant METADATA_TOPIC = keccak256("MetadataUpdate(uint256)");
    bytes32 internal constant BATCH_TOPIC = keccak256("BatchMetadataUpdate(uint256,uint256)");

    /// @dev Drains the recorded logs and counts `MetadataUpdate(id)` from `nft`. An update for another
    /// ID or a batch update fails, so the count is exact rather than "at least one".
    function metadataUpdates(address nft, uint256 id) internal returns (uint256 count) {
        (count,) = tally(nft, id);
    }

    function tally(address nft, uint256 id) internal returns (uint256 updates, uint256 transfers) {
        Cheats.Log[] memory entries = cheats.getRecordedLogs();
        for (uint256 i; i < entries.length; ++i) {
            if (entries[i].emitter != nft) continue;
            bytes32 topic = entries[i].topics[0];
            require(topic != BATCH_TOPIC, "batch update");
            if (topic == TRANSFER_TOPIC) ++transfers;
            if (topic == METADATA_TOPIC) {
                require(entries[i].topics.length == 1, "update topics");
                require(keccak256(entries[i].data) == keccak256(abi.encode(id)), "update id");
                ++updates;
            }
        }
    }
}

/// @dev Sorted-pair tree over packed 20-byte leaves. An odd node is promoted unchanged, so leaves sit
/// at different depths and proofs have different lengths.
abstract contract SortedTree {
    function leaf(address account) internal pure returns (bytes32) {
        return keccak256(abi.encodePacked(bytes20(account)));
    }

    function pair(bytes32 a, bytes32 b) internal pure returns (bytes32) {
        return a < b ? keccak256(bytes.concat(a, b)) : keccak256(bytes.concat(b, a));
    }

    function prove(bytes32[] memory layer, uint256 index) internal pure returns (bytes32 root, bytes32[] memory proof) {
        bytes32[] memory siblings = new bytes32[](32);
        uint256 used;
        while (layer.length > 1) {
            bytes32[] memory next = new bytes32[]((layer.length + 1) / 2);
            for (uint256 i; i < layer.length / 2; ++i) {
                next[i] = pair(layer[2 * i], layer[2 * i + 1]);
            }
            if (layer.length % 2 == 1) next[next.length - 1] = layer[layer.length - 1];
            if ((index ^ 1) < layer.length) siblings[used++] = layer[index ^ 1];
            index /= 2;
            layer = next;
        }
        root = layer[0];
        proof = new bytes32[](used);
        for (uint256 i; i < used; ++i) {
            proof[i] = siblings[i];
        }
    }
}

/// @dev Stands in for the launch factory: creates by CREATE2 and returns zero when the constructor reverts.
contract Create2Factory {
    function deploy(bytes memory code, bytes32 salt) external returns (address created) {
        assembly ("memory-safe") {
            created := create2(0, add(code, 32), mload(code), salt)
        }
    }
}

contract PSTLaunchTest is Fixture, LogReader {
    bytes32 private constant SALT = keccak256("launch");

    function deployFromFactory() private returns (Create2Factory factory, address created) {
        factory = new Create2Factory();
        created = factory.deploy(type(PST).creationCode, SALT);
    }

    /// The launch creates PST by CREATE2 from its factory with no arguments and no later call.
    function testFactoryCreate2DeploymentIsCompleteAndOwnerless() public {
        (Create2Factory factory, address created) = deployFromFactory();
        bytes32 digest =
            keccak256(abi.encodePacked(bytes1(0xff), address(factory), SALT, keccak256(type(PST).creationCode)));
        require(created != address(0) && created == address(uint160(uint256(digest))), "create2 address");
        require(created.code.length > 0 && created.code.length <= 24_576, "runtime size");
        PST nft = PST(created);
        require(nft.treasury() == MEMBER && nft.totalSupply() == 0 && nft.MAX_SUPPLY() == 28, "configuration");
        require(nft.merkleRoot() == 0x2d28386345be0603e2ca44176202d283b31533202b8070b80db670540dea8bb8, "root");
        require(keccak256(bytes(nft.symbol())) == keccak256("PST"), "symbol");

        // The factory is msg.sender in the constructor and tx.origin is the launch wallet: neither gets anything.
        require(nft.balanceOf(address(factory)) == 0 && nft.balanceOf(tx.origin) == 0, "premint");
        require(!nft.claimed(address(factory)) && !nft.isAllowed(address(factory), empty), "factory allowed");
        require(!nft.isAllowed(tx.origin, empty) && !nft.isAllowed(address(this), empty), "deployer allowed");
        vm.expectRevert(PSTCore.InvalidProof.selector);
        vm.prank(address(factory));
        nft.claim(empty);
        // No owner or admin surface exists to hand over.
        (bool hasOwner,) = created.staticcall(abi.encodeWithSignature("owner()"));
        (bool hasAdmin,) = created.staticcall(abi.encodeWithSignature("admin()"));
        (bool hasPause,) = created.staticcall(abi.encodeWithSignature("paused()"));
        require(!hasOwner && !hasAdmin && !hasPause, "admin surface");

        // The factory-created collection needs no initialization call before the claim works.
        vm.prank(MEMBER);
        nft.claim(empty);
        require(nft.ownerOf(1) == MEMBER && nft.totalSupply() == 1, "claim after launch");
        checkURI(nft, 1, "aperiodic-01", "Penrose kite", MEMBER);
    }

    function testFactoryCreate2DeploymentFailsOffSepolia() public {
        uint256[6] memory chains = [uint256(1), 56, 4663, 8453, 11155110, 11155112];
        Create2Factory factory = new Create2Factory();
        for (uint256 i; i < chains.length; ++i) {
            vm.chainId(chains[i]);
            require(factory.deploy(type(PST).creationCode, SALT) == address(0), "deployed off Sepolia");
            vm.expectRevert(PSTCore.WrongChain.selector);
            new PST();
        }
        vm.chainId(11155111);
        require(factory.deploy(type(PST).creationCode, SALT) != address(0), "Sepolia");
    }

    function testFuzzChainGuard(uint64 chain) public {
        if (chain == 11155111) chain = 1;
        vm.chainId(chain);
        vm.expectRevert(PSTCore.WrongChain.selector);
        new PST();
    }

    /// Same walk as the launch's protected floor: no reachable DELEGATECALL, CALLCODE or SELFDESTRUCT.
    function testRuntimeHasNoForbiddenOpcodes() public {
        (, address created) = deployFromFactory();
        bytes memory code = created.code;
        bool reachable = true;
        for (uint256 j; j < code.length; ++j) {
            uint8 op = uint8(code[j]);
            if (op == 0x5b) reachable = true;
            if (op >= 0x60 && op <= 0x7f) {
                j += op - 0x5f;
                continue;
            }
            if (reachable) require(op != 0xf4 && op != 0xf2 && op != 0xff, "forbidden opcode");
            if (op == 0x00 || op == 0x56 || op == 0xf3 || op == 0xfd || op == 0xfe || op == 0xff) reachable = false;
        }
    }

    /// Pins the selectors, event topics and errors that docs/abi/PST.json documents for the claim site.
    function testAbiSurfaceMatchesDocumentedSelectors() public view {
        PST nft;
        require(nft.claim.selector == 0xb391c508, "claim(bytes32[])");
        require(nft.isAllowed.selector == 0x8f4b3c02, "isAllowed(address,bytes32[])");
        require(nft.claimed.selector == 0xc884ef83, "claimed(address)");
        require(nft.treasury.selector == 0x61d027b3, "treasury()");
        require(nft.merkleRoot.selector == 0x2eb4a7ab, "merkleRoot()");
        require(nft.totalSupply.selector == 0x18160ddd, "totalSupply()");
        require(nft.MAX_SUPPLY.selector == 0x32cb6b0c, "MAX_SUPPLY()");
        require(nft.royaltyInfo.selector == 0x2a55205a, "royaltyInfo(uint256,uint256)");
        require(nft.tokenURI.selector == 0xc87b56dd, "tokenURI(uint256)");
        require(nft.ownerOf.selector == 0x6352211e, "ownerOf(uint256)");
        require(nft.balanceOf.selector == 0x70a08231, "balanceOf(address)");
        require(nft.supportsInterface.selector == 0x01ffc9a7, "supportsInterface(bytes4)");
        require(type(IERC721).interfaceId == 0x80ac58cd && type(IERC2981).interfaceId == 0x2a55205a, "interfaces");
        require(IERC721.Transfer.selector == TRANSFER_TOPIC, "Transfer");
        require(IERC4906.MetadataUpdate.selector == METADATA_TOPIC, "MetadataUpdate");
        require(IERC4906.BatchMetadataUpdate.selector == BATCH_TOPIC, "BatchMetadataUpdate");
        require(PSTCore.WrongChain.selector == bytes4(keccak256("WrongChain()")), "WrongChain");
        require(PSTCore.AlreadyClaimed.selector == bytes4(keccak256("AlreadyClaimed()")), "AlreadyClaimed");
        require(PSTCore.InvalidProof.selector == bytes4(keccak256("InvalidProof()")), "InvalidProof");
        require(PSTCore.SoldOut.selector == bytes4(keccak256("SoldOut()")), "SoldOut");
    }

    function testMintEmitsNoMetadataUpdate() public {
        PST nft = new PST();
        cheats.recordLogs();
        vm.prank(MEMBER);
        nft.claim(empty);
        (uint256 updates, uint256 transfers) = tally(address(nft), 1);
        require(updates == 0 && transfers == 1, "mint logs");
    }

    function testSelfTransferEmitsNoMetadataUpdate() public {
        PST nft = new PST();
        vm.prank(MEMBER);
        nft.claim(empty);
        cheats.recordLogs();
        vm.prank(MEMBER);
        nft.transferFrom(MEMBER, MEMBER, 1);
        vm.prank(MEMBER);
        nft.safeTransferFrom(MEMBER, MEMBER, 1);
        (uint256 updates, uint256 transfers) = tally(address(nft), 1);
        require(updates == 0 && transfers == 2 && nft.ownerOf(1) == MEMBER, "self transfer logs");
        checkURI(nft, 1, "aperiodic-01", "Penrose kite", MEMBER);
    }

    function testEveryHolderChangeEmitsExactlyOneMetadataUpdate() public {
        PST nft = new PST();
        address third = address(0xCAFE);
        vm.prank(MEMBER);
        nft.claim(empty);
        cheats.recordLogs();

        vm.prank(MEMBER);
        nft.transferFrom(MEMBER, OTHER, 1);
        require(metadataUpdates(address(nft), 1) == 1, "transferFrom");

        vm.prank(OTHER);
        nft.safeTransferFrom(OTHER, third, 1);
        require(metadataUpdates(address(nft), 1) == 1, "safeTransferFrom");

        vm.prank(third);
        nft.safeTransferFrom(third, MEMBER, 1, "data");
        require(metadataUpdates(address(nft), 1) == 1, "safeTransferFrom with data");

        // Approvals alone change no holder.
        vm.prank(MEMBER);
        nft.approve(OTHER, 1);
        vm.prank(MEMBER);
        nft.setApprovalForAll(third, true);
        require(metadataUpdates(address(nft), 1) == 0, "approvals");

        vm.prank(OTHER);
        nft.transferFrom(MEMBER, OTHER, 1);
        require(metadataUpdates(address(nft), 1) == 1, "approved spender");

        vm.prank(OTHER);
        nft.setApprovalForAll(third, true);
        require(metadataUpdates(address(nft), 1) == 0, "operator approval");
        vm.prank(third);
        nft.safeTransferFrom(OTHER, MEMBER, 1);
        require(metadataUpdates(address(nft), 1) == 1, "operator");

        require(nft.ownerOf(1) == MEMBER && nft.totalSupply() == 1 && nft.claimed(MEMBER), "end state");
        checkURI(nft, 1, "aperiodic-01", "Penrose kite", MEMBER);
    }
}

/// @dev An allowlisted wallet contract whose mint callback refuses, claims for a second account,
/// or moves the token on before the mint returns.
contract Claimer is IERC721Receiver {
    enum Plan {
        Accept,
        Refuse,
        Nest,
        NestAndCatch,
        Forward
    }

    error Refused();

    Plan private plan;
    Claimer private peer;
    bytes32[] private peerProof;
    address private sink;
    uint256 public received;
    bytes public peerFailure;

    function set(Plan plan_, Claimer peer_, bytes32[] calldata peerProof_, address sink_) external {
        (plan, peer, peerProof, sink) = (plan_, peer_, peerProof_, sink_);
    }

    function mint(PSTCore nft, bytes32[] calldata proof) external {
        nft.claim(proof);
    }

    function onERC721Received(address operator, address from, uint256 id, bytes calldata data)
        external
        returns (bytes4)
    {
        PSTCore nft = PSTCore(msg.sender);
        require(operator == address(this) && from == address(0) && data.length == 0, "mint callback");
        // Claim state, supply and the ID are all written before the receiver is called.
        require(nft.claimed(address(this)) && nft.totalSupply() == id && nft.ownerOf(id) == address(this), "order");
        received = id;
        if (plan == Plan.Refuse) revert Refused();
        if (plan == Plan.Nest) peer.mint(nft, peerProof);
        if (plan == Plan.NestAndCatch) {
            try peer.mint(nft, peerProof) {
                revert("peer accepted");
            } catch (bytes memory reason) {
                peerFailure = reason;
            }
            require(nft.totalSupply() == id && !nft.claimed(address(peer)), "inner rollback");
        }
        if (plan == Plan.Forward) nft.transferFrom(address(this), sink, id);
        return IERC721Receiver.onERC721Received.selector;
    }
}

contract TreeLaunchTest is Fixture, LogReader, SortedTree {
    function one(bytes32 node) private pure returns (bytes32[] memory proof) {
        proof = new bytes32[](1);
        proof[0] = node;
    }

    function two(bytes32 first, bytes32 second) private pure returns (bytes32[] memory proof) {
        proof = new bytes32[](2);
        (proof[0], proof[1]) = (first, second);
    }

    function wallets() private returns (Claimer a, Claimer b, TestCollection nft) {
        a = new Claimer();
        b = new Claimer();
        nft = new TestCollection(pair(leaf(address(a)), leaf(address(b))));
    }

    /// A's mint callback has B claim: A keeps the earlier ID, B gets the next, nothing is skipped or reused.
    function testReceiverCallbackClaimsForSecondAccount() public {
        (Claimer a, Claimer b, TestCollection nft) = wallets();
        a.set(Claimer.Plan.Nest, b, one(leaf(address(a))), address(0));
        cheats.recordLogs();
        a.mint(nft, one(leaf(address(b))));
        (uint256 updates, uint256 transfers) = tally(address(nft), 0);
        require(updates == 0 && transfers == 2, "nested mint logs");
        require(nft.ownerOf(1) == address(a) && nft.ownerOf(2) == address(b) && nft.totalSupply() == 2, "ids");
        require(a.received() == 1 && b.received() == 2, "callback ids");
        require(nft.claimed(address(a)) && nft.claimed(address(b)), "claimed");
        require(nft.balanceOf(address(a)) == 1 && nft.balanceOf(address(b)) == 1, "balances");
        checkURI(nft, 1, "aperiodic-01", "Penrose kite", address(a));
        checkURI(nft, 2, "aperiodic-02", "Penrose dart", address(b));
        vm.expectRevert(PSTCore.AlreadyClaimed.selector);
        b.mint(nft, one(leaf(address(a))));
        vm.expectRevert(PSTCore.AlreadyClaimed.selector);
        a.mint(nft, one(leaf(address(b))));
    }

    /// The inner account refuses and the outer callback lets that bubble: both claims roll back.
    function testNestedRefusalRollsBackBothClaims() public {
        (Claimer a, Claimer b, TestCollection nft) = wallets();
        a.set(Claimer.Plan.Nest, b, one(leaf(address(a))), address(0));
        b.set(Claimer.Plan.Refuse, Claimer(address(0)), empty, address(0));
        vm.expectRevert(Claimer.Refused.selector);
        a.mint(nft, one(leaf(address(b))));
        require(nft.totalSupply() == 0 && !nft.claimed(address(a)) && !nft.claimed(address(b)), "rollback");
        require(nft.balanceOf(address(a)) == 0 && nft.balanceOf(address(b)) == 0, "balances");
        require(a.received() == 0 && b.received() == 0, "callback state");
    }

    /// The outer callback catches the inner refusal: only the inner claim rolls back and its place stays open.
    function testCaughtNestedRefusalKeepsOuterClaimAndFreesInnerPlace() public {
        (Claimer a, Claimer b, TestCollection nft) = wallets();
        a.set(Claimer.Plan.NestAndCatch, b, one(leaf(address(a))), address(0));
        b.set(Claimer.Plan.Refuse, Claimer(address(0)), empty, address(0));
        a.mint(nft, one(leaf(address(b))));
        require(keccak256(a.peerFailure()) == keccak256(abi.encodeWithSelector(Claimer.Refused.selector)), "reason");
        require(nft.totalSupply() == 1 && nft.ownerOf(1) == address(a) && nft.claimed(address(a)), "outer");
        require(!nft.claimed(address(b)) && nft.balanceOf(address(b)) == 0, "inner");
        b.set(Claimer.Plan.Accept, Claimer(address(0)), empty, address(0));
        b.mint(nft, one(leaf(address(a))));
        require(nft.totalSupply() == 2 && nft.ownerOf(2) == address(b) && nft.claimed(address(b)), "retry");
    }

    /// The callback sends the token away mid-mint: one holder change, the claim stays spent.
    function testCallbackForwardsTokenDuringMint() public {
        (Claimer a, Claimer b, TestCollection nft) = wallets();
        bytes32[] memory proof = one(leaf(address(b)));
        a.set(Claimer.Plan.Forward, Claimer(address(0)), empty, OTHER);
        cheats.recordLogs();
        a.mint(nft, proof);
        (uint256 updates, uint256 transfers) = tally(address(nft), 1);
        require(updates == 1 && transfers == 2, "forward logs");
        require(nft.ownerOf(1) == OTHER && nft.balanceOf(address(a)) == 0 && nft.balanceOf(OTHER) == 1, "holder");
        require(nft.totalSupply() == 1 && nft.claimed(address(a)) && !nft.claimed(OTHER), "claim state");
        checkURI(nft, 1, "aperiodic-01", "Penrose kite", OTHER);
        vm.expectRevert(PSTCore.AlreadyClaimed.selector);
        a.mint(nft, proof);
        require(nft.totalSupply() == 1, "replay");
    }

    /// Reentry cannot pass the cap: the 28th claimant's callback cannot mint a 29th for another account.
    function testNestedClaimAtCapIsSoldOut() public {
        Claimer a = new Claimer();
        Claimer b = new Claimer();
        bytes32[] memory leaves = new bytes32[](29);
        for (uint256 i; i < 27; ++i) {
            leaves[i] = leaf(address(uint160(0x2000 + i)));
        }
        (leaves[27], leaves[28]) = (leaf(address(a)), leaf(address(b)));
        (bytes32 root,) = prove(leaves, 0);
        TestCollection nft = new TestCollection(root);
        for (uint256 i; i < 27; ++i) {
            (, bytes32[] memory proof) = prove(leaves, i);
            vm.prank(address(uint160(0x2000 + i)));
            nft.claim(proof);
        }
        (, bytes32[] memory proofA) = prove(leaves, 27);
        (, bytes32[] memory proofB) = prove(leaves, 28);
        require(nft.isAllowed(address(a), proofA) && nft.isAllowed(address(b), proofB), "members");

        a.set(Claimer.Plan.Nest, b, proofB, address(0));
        vm.expectRevert(PSTCore.SoldOut.selector);
        a.mint(nft, proofA);
        require(nft.totalSupply() == 27 && !nft.claimed(address(a)) && !nft.claimed(address(b)), "bubbled");

        a.set(Claimer.Plan.NestAndCatch, b, proofB, address(0));
        a.mint(nft, proofA);
        require(keccak256(a.peerFailure()) == keccak256(abi.encodeWithSelector(PSTCore.SoldOut.selector)), "reason");
        require(nft.totalSupply() == 28 && nft.ownerOf(28) == address(a) && nft.claimed(address(a)), "last place");
        require(!nft.claimed(address(b)) && nft.balanceOf(address(b)) == 0, "no 29th");
        checkURI(nft, 28, "eintile-24", "eintile-24", address(a));
        vm.expectRevert(abi.encodeWithSignature("ERC721NonexistentToken(uint256)", 29));
        nft.ownerOf(29);
    }

    /// Three leaves, built by hand: z sits one level above x and y, so the proofs differ in length.
    function testUnevenThreeLeafTree() public {
        (address x, address y, address z) = (address(0xA11CE), address(0xB0B0), address(0xC0DE));
        bytes32 xy = pair(leaf(x), leaf(y));
        bytes32 root = pair(xy, leaf(z));
        TestCollection nft = new TestCollection(root);

        require(nft.isAllowed(z, one(xy)), "z");
        require(nft.isAllowed(x, two(leaf(y), leaf(z))), "x");
        require(nft.isAllowed(y, two(leaf(x), leaf(z))), "y");

        require(!nft.isAllowed(x, two(leaf(z), leaf(y))), "x swapped");
        require(!nft.isAllowed(z, two(leaf(x), leaf(y))), "z with leaves");
        require(!nft.isAllowed(x, one(xy)) && !nft.isAllowed(y, one(xy)), "z's proof for x or y");
        require(!nft.isAllowed(z, two(leaf(y), leaf(z))), "x's proof for z");
        require(!nft.isAllowed(x, one(leaf(y))) && !nft.isAllowed(z, empty) && !nft.isAllowed(x, empty), "short");
        require(!nft.isAllowed(OTHER, one(xy)) && !nft.isAllowed(OTHER, two(leaf(y), leaf(z))), "outsider");

        // The hand-built tree and the generic builder agree.
        bytes32[] memory leaves = new bytes32[](3);
        (leaves[0], leaves[1], leaves[2]) = (leaf(x), leaf(y), leaf(z));
        (bytes32 built, bytes32[] memory proofZ) = prove(leaves, 2);
        (, bytes32[] memory proofX) = prove(leaves, 0);
        require(built == root && proofZ.length == 1 && proofZ[0] == xy && proofX.length == 2, "builder");

        vm.expectRevert(PSTCore.InvalidProof.selector);
        vm.prank(x);
        nft.claim(one(xy));
        vm.prank(z);
        nft.claim(one(xy));
        vm.prank(x);
        nft.claim(two(leaf(y), leaf(z)));
        vm.prank(y);
        nft.claim(two(leaf(x), leaf(z)));
        require(nft.ownerOf(1) == z && nft.ownerOf(2) == x && nft.ownerOf(3) == y && nft.totalSupply() == 3, "ids");
    }

    function member(uint256 seed, uint256 i) private pure returns (address) {
        return address(uint160(uint256(keccak256(abi.encode("member", seed, i)))));
    }

    /// Any tree size from the singleton up, any leaf: its proof passes and nothing near it does.
    function testFuzzUnevenTreeProofs(uint256 seed, uint8 size, uint8 pick) public {
        uint256 count = 1 + uint256(size) % 41;
        uint256 index = uint256(pick) % count;
        bytes32[] memory leaves = new bytes32[](count);
        for (uint256 i; i < count; ++i) {
            leaves[i] = leaf(member(seed, i));
        }
        (bytes32 root, bytes32[] memory proof) = prove(leaves, index);
        TestCollection nft = new TestCollection(root);
        address who = member(seed, index);
        require(nft.isAllowed(who, proof), "member");
        require(!nft.isAllowed(member(seed, count), proof), "outsider");

        bytes32[] memory longer = new bytes32[](proof.length + 1);
        for (uint256 i; i < proof.length; ++i) {
            longer[i] = proof[i];
        }
        longer[proof.length] = bytes32(seed);
        require(!nft.isAllowed(who, longer), "extra sibling");

        if (proof.length > 0) {
            bytes32[] memory shorter = new bytes32[](proof.length - 1);
            for (uint256 i; i < shorter.length; ++i) {
                shorter[i] = proof[i];
            }
            require(!nft.isAllowed(who, shorter), "missing sibling");
            bytes32[] memory bent = new bytes32[](proof.length);
            for (uint256 i; i < proof.length; ++i) {
                bent[i] = proof[i];
            }
            bent[uint256(pick) % proof.length] ^= bytes32(uint256(1));
            require(!nft.isAllowed(who, bent), "bent sibling");
            vm.expectRevert(PSTCore.InvalidProof.selector);
            vm.prank(who);
            nft.claim(bent);
        }

        vm.prank(who);
        nft.claim(proof);
        require(nft.ownerOf(1) == who && nft.totalSupply() == 1 && nft.claimed(who), "claim");
        require(nft.isAllowed(who, proof), "membership after claim");
    }
}

/// @dev Drives claims and transfers for 31 allowlisted accounts and records any step that went wrong.
/// Reverts inside a handler are ignored by the invariant runner, so failures are stored, not thrown.
contract ClaimHandler is LogReader, SortedTree {
    uint256 public constant ACTORS = 31;

    TestCollection public immutable nft;
    bytes32[] private leaves;
    uint256 public claims;
    uint256 public moves;
    string public broken;
    mapping(address => bool) private hasClaimed;

    constructor() {
        for (uint256 i; i < ACTORS; ++i) {
            leaves.push(leaf(actor(i)));
        }
        (bytes32 root,) = prove(leaves, 0);
        nft = new TestCollection(root);
        cheats.recordLogs();
    }

    function actor(uint256 i) public pure returns (address) {
        return address(uint160(0x3000 + i));
    }

    /// @dev Three calls in four steer to an account that has not claimed, so runs reach the cap.
    function claim(uint256 seed, bool bend) external {
        uint256 index = seed % ACTORS;
        if ((seed >> 16) % 4 != 0) {
            for (uint256 i; i < ACTORS && hasClaimed[actor(index)]; ++i) {
                index = (index + 1) % ACTORS;
            }
        }
        address who = actor(index);
        (, bytes32[] memory proof) = prove(leaves, index);
        if (bend) proof[seed % proof.length] ^= bytes32(uint256(1));
        bool expected = !bend && !hasClaimed[who] && claims < 28;
        cheats.getRecordedLogs();
        cheats.prank(who);
        try nft.claim(proof) {
            if (!expected) broken = "claim succeeded";
            hasClaimed[who] = true;
            ++claims;
            (uint256 updates, uint256 transfers) = tally(address(nft), claims);
            if (updates != 0 || transfers != 1 || nft.ownerOf(claims) != who) broken = "mint";
        } catch {
            if (expected) broken = "claim refused";
        }
    }

    function move(uint256 idSeed, uint256 toSeed, uint256 how) external {
        uint256 supply = nft.totalSupply();
        if (supply == 0) return;
        uint256 id = 1 + idSeed % supply;
        address from = nft.ownerOf(id);
        address to = actor(toSeed % ACTORS);
        address agent = actor((toSeed / ACTORS) % ACTORS);
        cheats.getRecordedLogs();
        how %= 4;
        if (how == 0) {
            cheats.prank(from);
            nft.transferFrom(from, to, id);
        } else if (how == 1) {
            cheats.prank(from);
            nft.safeTransferFrom(from, to, id);
        } else if (how == 2) {
            cheats.prank(from);
            nft.approve(agent, id);
            cheats.prank(agent);
            nft.transferFrom(from, to, id);
        } else {
            cheats.prank(from);
            nft.setApprovalForAll(agent, true);
            cheats.prank(agent);
            nft.safeTransferFrom(from, to, id, "");
        }
        (uint256 updates, uint256 transfers) = tally(address(nft), id);
        if (updates != (from == to ? 0 : 1) || transfers != 1 || nft.ownerOf(id) != to) broken = "move";
        ++moves;
    }
}

contract PSTInvariantTest is Fixture {
    struct FuzzSelector {
        address addr;
        bytes4[] selectors;
    }

    ClaimHandler private handler;
    TestCollection private nft;

    function setUp() public override {
        super.setUp();
        handler = new ClaimHandler();
        nft = handler.nft();
    }

    function targetContracts() public view returns (address[] memory targets) {
        targets = new address[](1);
        targets[0] = address(handler);
    }

    function targetSelectors() public view returns (FuzzSelector[] memory targets) {
        targets = new FuzzSelector[](1);
        targets[0].addr = address(handler);
        targets[0].selectors = new bytes4[](2);
        targets[0].selectors[0] = ClaimHandler.claim.selector;
        targets[0].selectors[1] = ClaimHandler.move.selector;
    }

    /// totalSupply == number of addresses that claimed == number of minted IDs, at every step.
    /// forge-config: default.invariant.runs = 48
    /// forge-config: default.invariant.depth = 128
    function invariant_supplyEqualsClaimedAccountsAndMintedIds() public view {
        require(bytes(handler.broken()).length == 0, handler.broken());
        uint256 supply = nft.totalSupply();
        require(supply == handler.claims() && supply <= 28, "supply");
        uint256 claimedAccounts;
        uint256 held;
        for (uint256 i; i < handler.ACTORS(); ++i) {
            address who = handler.actor(i);
            if (nft.claimed(who)) ++claimedAccounts;
            held += nft.balanceOf(who);
        }
        require(claimedAccounts == supply && held == supply, "claimed accounts and balances");
        for (uint256 id; id <= 29; ++id) {
            (bool minted,) = address(nft).staticcall(abi.encodeCall(nft.ownerOf, (id)));
            require(minted == (id >= 1 && id <= supply), "minted ids");
        }
        require(address(nft).balance == 0, "ether held");
    }
}
