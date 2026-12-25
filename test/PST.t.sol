// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {PST, PSTCore} from "../src/PST.sol";
import {IERC721Receiver} from "@openzeppelin/contracts/token/ERC721/IERC721Receiver.sol";
import {IERC4906} from "@openzeppelin/contracts/interfaces/IERC4906.sol";
import {IERC721} from "@openzeppelin/contracts/token/ERC721/IERC721.sol";
import {Base64} from "@openzeppelin/contracts/utils/Base64.sol";
import {Strings} from "@openzeppelin/contracts/utils/Strings.sol";

interface Vm {
    function chainId(uint256) external;
    function prank(address) external;
    function deal(address, uint256) external;
    function expectRevert(bytes4) external;
    function expectRevert(bytes calldata) external;
    function expectEmit(bool, bool, bool, bool, address) external;
}

abstract contract Fixture {
    Vm internal constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));
    address internal constant MEMBER = 0x4e0fA57Bde726079356537E2F34d671E9F41ADbc;
    address internal constant OTHER = address(0xB0B);
    bytes32[] internal empty;

    function setUp() public virtual {
        vm.chainId(11155111);
    }

    function checkURI(PSTCore nft, uint256 id, string memory key, string memory title, address holder) internal view {
        string memory words = id < 6 ? "[]" : string.concat('["', key, '"]');
        string memory expected = string.concat(
            '{"name":"',
            title,
            '","tile":"',
            title,
            '","tile_id":"',
            key,
            '","words":',
            words,
            ',"place_value":1,"$PLACE":1,"holder_address":"',
            Strings.toHexString(holder),
            '","bound_key":null}'
        );
        require(
            keccak256(bytes(nft.tokenURI(id)))
                == keccak256(bytes(string.concat("data:application/json;base64,", Base64.encode(bytes(expected))))),
            "metadata"
        );
    }
}

contract PSTTest is Fixture {
    PST private nft;

    function setUp() public override {
        super.setUp();
        nft = new PST();
    }

    function testMainnetDeploymentReverts() public {
        vm.chainId(1);
        vm.expectRevert(PSTCore.WrongChain.selector);
        new PST();
    }

    function testInterfacesAndIdentity() public view {
        require(keccak256(bytes(nft.name())) == keccak256("Personal Superposition Token (P$T)"));
        require(keccak256(bytes(nft.symbol())) == keccak256("PST"));
        require(nft.supportsInterface(0x01ffc9a7) && nft.supportsInterface(0x80ac58cd));
        require(nft.supportsInterface(0x5b5e139f) && nft.supportsInterface(0x49064906));
        require(nft.supportsInterface(0x2a55205a) && !nft.supportsInterface(0xffffffff));
    }

    function testSingletonFreeClaim() public {
        require(nft.totalSupply() == 0 && nft.MAX_SUPPLY() == 28 && nft.treasury() == MEMBER);
        require(nft.merkleRoot() == 0x2d28386345be0603e2ca44176202d283b31533202b8070b80db670540dea8bb8);
        require(nft.merkleRoot() == keccak256(abi.encodePacked(MEMBER)));
        require(nft.merkleRoot() != keccak256(abi.encode(MEMBER)));
        require(nft.isAllowed(MEMBER, empty) && !nft.claimed(MEMBER));
        uint256 beforeBalance = MEMBER.balance;
        vm.expectEmit(true, true, true, true, address(nft));
        emit IERC721.Transfer(address(0), MEMBER, 1);
        vm.prank(MEMBER);
        nft.claim(empty);
        require(nft.claimed(MEMBER) && nft.isAllowed(MEMBER, empty));
        require(nft.ownerOf(1) == MEMBER && nft.totalSupply() == 1 && nft.balanceOf(MEMBER) == 1);
        require(MEMBER.balance == beforeBalance && address(nft).balance == 0);
        checkURI(nft, 1, "aperiodic-01", "Penrose kite", MEMBER);
    }

    function testOutsiderAndExtraSibling() public {
        require(!nft.isAllowed(OTHER, empty));
        vm.expectRevert(PSTCore.InvalidProof.selector);
        vm.prank(OTHER);
        nft.claim(empty);
        vm.expectRevert(PSTCore.InvalidProof.selector);
        vm.prank(MEMBER);
        nft.claim(new bytes32[](1));
        require(!nft.claimed(MEMBER) && !nft.claimed(OTHER) && nft.totalSupply() == 0);
    }

    function testNonpayable() public {
        vm.deal(MEMBER, 1);
        vm.prank(MEMBER);
        (bool ok,) = address(nft).call{value: 1}(abi.encodeCall(PSTCore.claim, (empty)));
        require(!ok && nft.totalSupply() == 0 && MEMBER.balance == 1);
    }

    function testUnmintedMetadata() public {
        vm.expectRevert(abi.encodeWithSignature("ERC721NonexistentToken(uint256)", 0));
        nft.tokenURI(0);
        vm.expectRevert(abi.encodeWithSignature("ERC721NonexistentToken(uint256)", 1));
        nft.tokenURI(1);
    }

    function testUntaxedTransferRefreshAndReplay() public {
        vm.prank(MEMBER);
        nft.claim(empty);
        vm.deal(address(nft), 2 ether);
        vm.deal(MEMBER, 1 ether);
        vm.deal(OTHER, 3 ether);
        vm.expectEmit(true, true, true, true, address(nft));
        emit IERC721.Transfer(MEMBER, OTHER, 1);
        vm.expectEmit(false, false, false, true, address(nft));
        emit IERC4906.MetadataUpdate(1);
        vm.prank(MEMBER);
        nft.transferFrom(MEMBER, OTHER, 1);
        require(MEMBER.balance == 1 ether && OTHER.balance == 3 ether && address(nft).balance == 2 ether);
        require(nft.balanceOf(MEMBER) == 0 && nft.balanceOf(OTHER) == 1 && nft.ownerOf(1) == OTHER);
        checkURI(nft, 1, "aperiodic-01", "Penrose kite", OTHER);
        vm.expectRevert(PSTCore.AlreadyClaimed.selector);
        vm.prank(MEMBER);
        nft.claim(empty);
        require(nft.claimed(MEMBER) && !nft.claimed(OTHER) && nft.totalSupply() == 1);
    }

    function testApprovalSafeTransferAndOperator() public {
        vm.prank(MEMBER);
        nft.claim(empty);
        vm.expectRevert(abi.encodeWithSignature("ERC721InsufficientApproval(address,uint256)", OTHER, 1));
        vm.prank(OTHER);
        nft.transferFrom(MEMBER, OTHER, 1);
        vm.prank(MEMBER);
        nft.approve(OTHER, 1);
        vm.prank(OTHER);
        nft.safeTransferFrom(MEMBER, OTHER, 1);
        require(nft.getApproved(1) == address(0));
        vm.prank(OTHER);
        nft.setApprovalForAll(address(this), true);
        nft.safeTransferFrom(OTHER, MEMBER, 1, "");
        require(nft.ownerOf(1) == MEMBER);
    }

    function testRoyaltyEdges() public view {
        testFuzzRoyalty(0, 0);
        testFuzzRoyalty(1, 49);
        testFuzzRoyalty(28, 50);
        testFuzzRoyalty(29, type(uint256).max);
    }

    function testFuzzRoyalty(uint256 id, uint256 price) public view {
        (address receiver, uint256 amount) = nft.royaltyInfo(id, price);
        require(receiver == MEMBER && amount == price / 50);
    }
}

contract TestCollection is PSTCore {
    constructor(bytes32 root) PSTCore(root) {}
}

contract Receiver is IERC721Receiver {
    error Refused();
    bool private reject = true;

    function accept() external {
        reject = false;
    }

    function mint(PSTCore nft) external {
        nft.claim(new bytes32[](0));
    }

    function onERC721Received(address operator, address from, uint256 id, bytes calldata) external returns (bytes4) {
        PSTCore nft = PSTCore(msg.sender);
        require(operator == address(this) && from == address(0));
        require(nft.claimed(address(this)) && nft.totalSupply() == id && nft.ownerOf(id) == address(this));
        if (reject) revert Refused();
        try nft.claim(new bytes32[](0)) {
            revert("replayed");
        } catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(PSTCore.AlreadyClaimed.selector)));
        }
        return IERC721Receiver.onERC721Received.selector;
    }
}

contract TreeTest is Fixture {
    function testRejectRollbackThenRetryWithCallbackReplay() public {
        Receiver wallet = new Receiver();
        TestCollection nft = new TestCollection(keccak256(abi.encodePacked(address(wallet))));
        vm.expectRevert(Receiver.Refused.selector);
        wallet.mint(nft);
        require(nft.totalSupply() == 0 && !nft.claimed(address(wallet)) && nft.balanceOf(address(wallet)) == 0);
        vm.expectRevert(abi.encodeWithSignature("ERC721NonexistentToken(uint256)", 1));
        nft.ownerOf(1);
        wallet.accept();
        wallet.mint(nft);
        require(nft.totalSupply() == 1 && nft.ownerOf(1) == address(wallet) && nft.claimed(address(wallet)));
    }

    function account(uint256 i) private pure returns (address) {
        return address(uint160(0x1000 + i));
    }

    // Complete binary tree with leaves at indices 32..63 and root at 1.
    function tree() private pure returns (bytes32[64] memory nodes) {
        for (uint256 i = 0; i < 32; ++i) {
            nodes[32 + i] = keccak256(abi.encodePacked(bytes20(account(i))));
        }
        for (uint256 i = 31; i > 0; --i) {
            bytes32 a = nodes[i * 2];
            bytes32 b = nodes[i * 2 + 1];
            if (a > b) (a, b) = (b, a);
            nodes[i] = keccak256(bytes.concat(a, b));
        }
    }

    function path(bytes32[64] memory nodes, uint256 i) private pure returns (bytes32[] memory proof) {
        proof = new bytes32[](5);
        uint256 cursor = 32 + i;
        for (uint256 j = 0; j < 5; ++j) {
            proof[j] = nodes[cursor ^ 1];
            cursor /= 2;
        }
    }

    function testProofOrderAndWrongAccount() public {
        bytes32[64] memory nodes = tree();
        TestCollection nft = new TestCollection(nodes[1]);
        bytes32[] memory proof = path(nodes, 3);
        require(nft.isAllowed(account(3), proof) && !nft.isAllowed(account(2), proof));
        (proof[0], proof[1]) = (proof[1], proof[0]);
        require(!nft.isAllowed(account(3), proof));
        vm.expectRevert(PSTCore.InvalidProof.selector);
        vm.prank(account(3));
        nft.claim(proof);
    }

    function testAllTilesInClaimOrderAndCap() public {
        bytes32[64] memory nodes = tree();
        TestCollection nft = new TestCollection(nodes[1]);
        string[5] memory shapes = ["Penrose kite", "Penrose dart", "Pinwheel", "ein-monotile", "loop-tile"];
        string[23] memory labels = [
            "eintile-02",
            "eintile-03",
            "eintile-04",
            "eintile-05",
            "eintile-06",
            "eintile-07",
            "eintile-08",
            "eintile-09",
            "eintile-10",
            "eintile-11",
            "eintile-12",
            "eintile-13",
            "eintile-14",
            "eintile-15",
            "eintile-16",
            "eintile-17",
            "eintile-18",
            "eintile-19",
            "eintile-20",
            "eintile-21",
            "eintile-22",
            "eintile-23",
            "eintile-24"
        ];
        for (uint256 id = 1; id <= 28; ++id) {
            uint256 i = 32 - id;
            vm.prank(account(i));
            nft.claim(path(nodes, i));
            require(nft.totalSupply() == id && nft.ownerOf(id) == account(i));
            if (id <= 5) {
                checkURI(nft, id, string.concat("aperiodic-0", Strings.toString(id)), shapes[id - 1], account(i));
            } else {
                checkURI(nft, id, labels[id - 6], labels[id - 6], account(i));
            }
        }
        require(nft.isAllowed(account(3), path(nodes, 3)));
        vm.expectRevert(PSTCore.SoldOut.selector);
        vm.prank(account(3));
        nft.claim(path(nodes, 3));
        require(!nft.claimed(account(3)) && nft.totalSupply() == 28);
    }
}
