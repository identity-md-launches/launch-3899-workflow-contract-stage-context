// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {PST, PSTCore} from "../src/PST.sol";
import {Fixture, TestCollection} from "./PST.t.sol";
import {LogReader, SortedTree} from "./PSTLaunch.t.sol";
import {IERC721Errors} from "@openzeppelin/contracts/interfaces/draft-IERC6093.sol";

interface LifecycleVm {
    function prank(address sender, address origin) external;
    function toBase64(bytes calldata data) external pure returns (string memory);
}

contract PSTLifecycleTest is Fixture {
    PST private nft;
    address private constant OPERATOR = address(0xCAFE);

    function setUp() public override {
        super.setUp();
        nft = new PST();
    }

    function _mint() private {
        vm.prank(MEMBER);
        nft.claim(empty);
    }

    function testOperatorCannotClaimUsingMemberOriginOrLaterOwnership() public {
        vm.prank(MEMBER);
        nft.setApprovalForAll(OPERATOR, true);
        vm.expectRevert(PSTCore.InvalidProof.selector);
        LifecycleVm(address(vm)).prank(OPERATOR, MEMBER);
        nft.claim(empty);
        require(nft.totalSupply() == 0 && !nft.claimed(MEMBER), "place consumed");

        _mint();
        vm.prank(OPERATOR);
        nft.transferFrom(MEMBER, OPERATOR, 1);
        vm.expectRevert(PSTCore.InvalidProof.selector);
        vm.prank(OPERATOR);
        nft.claim(empty);
        vm.expectRevert(PSTCore.AlreadyClaimed.selector);
        vm.prank(MEMBER);
        nft.claim(empty);
        require(nft.ownerOf(1) == OPERATOR && nft.totalSupply() == 1, "singleton reopened");
        require(nft.claimed(MEMBER) && !nft.claimed(OPERATOR), "claim status");
    }

    function testFuzzPaidClaimIsRefundedAndFreeRetryStillMintsFirstId(uint96 value) public {
        uint256 payment = uint256(value) + 1;
        vm.deal(MEMBER, payment);
        vm.prank(MEMBER);
        (bool ok,) = address(nft).call{value: payment}(abi.encodeCall(nft.claim, (empty)));
        require(!ok && MEMBER.balance == payment && address(nft).balance == 0, "paid claim");
        require(!nft.claimed(MEMBER) && nft.balanceOf(MEMBER) == 0 && nft.totalSupply() == 0, "consumed claim");
        _mint();
        require(nft.ownerOf(1) == MEMBER && nft.totalSupply() == 1 && MEMBER.balance == payment, "free retry");
    }

    function testRevertedTransfersPreserveApprovalButSelfTransferConsumesIt() public {
        _mint();
        vm.prank(MEMBER);
        nft.approve(OTHER, 1);
        vm.expectRevert(abi.encodeWithSelector(IERC721Errors.ERC721InvalidApprover.selector, OTHER));
        vm.prank(OTHER);
        nft.approve(OPERATOR, 1);
        vm.expectRevert(abi.encodeWithSelector(IERC721Errors.ERC721IncorrectOwner.selector, OTHER, 1, MEMBER));
        vm.prank(OTHER);
        nft.transferFrom(OTHER, OPERATOR, 1);
        vm.expectRevert(abi.encodeWithSelector(IERC721Errors.ERC721InvalidReceiver.selector, address(0)));
        vm.prank(OTHER);
        nft.safeTransferFrom(MEMBER, address(0), 1);
        require(nft.getApproved(1) == OTHER && nft.ownerOf(1) == MEMBER, "failed transfer changed rights");

        vm.prank(OTHER);
        nft.transferFrom(MEMBER, MEMBER, 1);
        require(nft.getApproved(1) == address(0) && nft.balanceOf(MEMBER) == 1, "self-transfer");
        vm.expectRevert(abi.encodeWithSelector(IERC721Errors.ERC721InsufficientApproval.selector, OTHER, 1));
        vm.prank(OTHER);
        nft.safeTransferFrom(MEMBER, OTHER, 1, "stale");
    }

    function testZeroAddressesAndUnissuedIdsAfterSingletonMint() public {
        _mint();
        vm.expectRevert(abi.encodeWithSelector(IERC721Errors.ERC721InvalidOwner.selector, address(0)));
        nft.balanceOf(address(0));
        vm.expectRevert(abi.encodeWithSelector(IERC721Errors.ERC721InvalidOperator.selector, address(0)));
        vm.prank(MEMBER);
        nft.setApprovalForAll(address(0), true);

        uint256[5] memory ids = [uint256(0), 2, 28, 29, type(uint256).max];
        for (uint256 i; i < ids.length; ++i) {
            uint256 id = ids[i];
            bytes memory missing = abi.encodeWithSelector(IERC721Errors.ERC721NonexistentToken.selector, id);
            vm.expectRevert(missing);
            nft.tokenURI(id);
            vm.expectRevert(missing);
            nft.getApproved(id);
            vm.expectRevert(missing);
            vm.prank(MEMBER);
            nft.approve(OTHER, id);
            vm.expectRevert(missing);
            vm.prank(MEMBER);
            nft.transferFrom(MEMBER, OTHER, id);
        }
        require(nft.ownerOf(1) == MEMBER && nft.totalSupply() == 1, "only ID 1");
    }

    function testFuzzRoyaltyRemainderAndUntaxedRoundTrip(uint256 price) public {
        vm.deal(MEMBER, 10 ether);
        vm.deal(OTHER, 1 ether);
        vm.deal(address(nft), 3 ether);
        _mint();
        (address payee, uint256 quote) = nft.royaltyInfo(1, price);
        uint256 covered = quote * 50;
        require(payee == MEMBER && covered <= price && price - covered < 50, "royalty rounding");
        vm.prank(MEMBER);
        nft.safeTransferFrom(MEMBER, OTHER, 1);
        (address newPayee, uint256 newQuote) = nft.royaltyInfo(1, price);
        require(newPayee == MEMBER && newQuote == quote, "royalty followed holder");
        require(
            MEMBER.balance == 10 ether && OTHER.balance == 1 ether && address(nft).balance == 3 ether, "outbound tax"
        );
        vm.prank(OTHER);
        nft.safeTransferFrom(OTHER, MEMBER, 1, "return");
        require(MEMBER.balance == 10 ether && OTHER.balance == 1 ether && address(nft).balance == 3 ether, "return tax");
        require(nft.balanceOf(MEMBER) == 1 && nft.balanceOf(OTHER) == 0 && nft.totalSupply() == 1, "round trip");
    }
}

contract PSTPieceTest is Fixture, SortedTree, LogReader {
    function testTwoValidPathsForOneAccountStillGiveOneClaim() public {
        bytes32[] memory leaves = new bytes32[](3);
        leaves[0] = leaf(MEMBER);
        leaves[1] = leaf(OTHER);
        leaves[2] = leaf(MEMBER);
        (bytes32 root, bytes32[] memory first) = prove(leaves, 0);
        (, bytes32[] memory second) = prove(leaves, 2);
        TestCollection nft = new TestCollection(root);
        require(first.length != second.length && nft.isAllowed(MEMBER, first) && nft.isAllowed(MEMBER, second), "paths");

        vm.prank(MEMBER);
        nft.claim(second);
        vm.prank(MEMBER);
        nft.transferFrom(MEMBER, OTHER, 1);
        vm.expectRevert(PSTCore.AlreadyClaimed.selector);
        vm.prank(MEMBER);
        nft.claim(first);
        require(nft.totalSupply() == 1 && nft.claimed(MEMBER) && nft.ownerOf(1) == OTHER, "duplicate claim");
    }

    // Use Foundry's encoder and literal documents independently of the collection's formatting libraries.
    function _uriHash(bytes memory document) private pure returns (bytes32) {
        return
            keccak256(
                bytes(string.concat("data:application/json;base64,", LifecycleVm(address(vm)).toBase64(document)))
            );
    }

    function testReceivingAShapeDoesNotConsumeAClaimOrChangeWordPieceMetadata() public {
        bytes32[] memory leaves = new bytes32[](6);
        for (uint256 i; i < leaves.length; ++i) {
            leaves[i] = leaf(address(uint160(0x1000 + i)));
        }
        (bytes32 root,) = prove(leaves, 0);
        TestCollection nft = new TestCollection(root);
        address collector = address(0x1000);
        bytes32 shape = _uriHash(
            '{"name":"Penrose kite","tile":"Penrose kite","tile_id":"aperiodic-01","words":[],'
            '"place_value":1,"$PLACE":1,"holder_address":"0x0000000000000000000000000000000000001000","bound_key":null}'
        );
        bytes32 word = _uriHash(
            '{"name":"eintile-02","tile":"eintile-02","tile_id":"eintile-02","words":["eintile-02"],'
            '"place_value":1,"$PLACE":1,"holder_address":"0x0000000000000000000000000000000000001000","bound_key":null}'
        );

        // Claim in reverse leaf order. The last claimant already owns the first piece by transfer.
        for (uint256 i = leaves.length; i > 0; --i) {
            address caller = address(uint160(0x1000 + i - 1));
            (, bytes32[] memory proof) = prove(leaves, i - 1);
            vm.prank(caller);
            nft.claim(proof);
            if (i == leaves.length) {
                vm.prank(caller);
                nft.transferFrom(caller, collector, 1);
                require(!nft.claimed(collector), "transfer used claim");
            }
            require(keccak256(bytes(nft.tokenURI(1))) == shape, "shape changed with supply");
        }
        require(nft.balanceOf(collector) == 2 && nft.ownerOf(6) == collector && nft.claimed(collector), "collector");
        require(keccak256(bytes(nft.tokenURI(6))) == word, "word document");

        vm.prank(collector);
        nft.approve(OTHER, 1);
        cheats.recordLogs();
        vm.prank(collector);
        nft.safeTransferFrom(collector, OTHER, 6);
        require(metadataUpdates(address(nft), 6) == 1, "wrong metadata event");
        require(nft.getApproved(1) == OTHER && keccak256(bytes(nft.tokenURI(1))) == shape, "other piece changed");
        checkURI(nft, 6, "eintile-02", "eintile-02", OTHER);
        vm.prank(OTHER);
        nft.transferFrom(OTHER, collector, 6);
        require(keccak256(bytes(nft.tokenURI(6))) == word && nft.totalSupply() == 6, "word round trip");
    }
}
