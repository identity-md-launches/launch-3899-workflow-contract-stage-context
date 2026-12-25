// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {PST, PSTCore} from "../src/PST.sol";
import {IERC721Receiver} from "@openzeppelin/contracts/token/ERC721/IERC721Receiver.sol";
import {IERC721Errors} from "@openzeppelin/contracts/interfaces/draft-IERC6093.sol";
import {WalletGas} from "./helpers/WalletGas.sol";

contract ReceiptWallet is IERC721Receiver {
    enum Reply {
        Accept,
        WrongSelector,
        ForwardThenRefuse
    }

    error Refused(uint256 id);
    event Received(bytes32 receipt);

    Reply public reply;
    bytes32 public receipt;

    function setReply(Reply next) external {
        reply = next;
    }

    function onERC721Received(address operator, address from, uint256 id, bytes calldata data)
        external
        returns (bytes4)
    {
        PST nft = PST(msg.sender);
        require(nft.ownerOf(id) == address(this) && nft.getApproved(id) == address(0), "unsettled transfer");
        if (from == address(0)) {
            require(nft.claimed(address(this)) && nft.totalSupply() == id, "unsettled claim");
        }

        // Include the hook's work in the wallet-gas event comparison, even if PST emits the same Transfer.
        receipt = keccak256(abi.encode(operator, from, id, data));
        emit Received(receipt);
        if (reply == Reply.WrongSelector) return bytes4(0);
        if (reply == Reply.ForwardThenRefuse) {
            nft.transferFrom(address(this), operator, id);
            revert Refused(id);
        }
        return IERC721Receiver.onERC721Received.selector;
    }
}

/// @dev Both safe transfer overloads and claim reach ERC721Utils.checkOnERC721Received's try/catch.
contract PSTWalletGasTest is WalletGas {
    PST private nft;
    address private member;
    address private constant SPENDER = address(0xB0B);
    bytes32[] private empty;

    function setUp() public {
        vm.chainId(11155111);
        nft = new PST();
        member = nft.treasury();
    }

    function testSingletonClaimAtWalletGasWithAndWithoutReceiverCode() public {
        bytes memory data = abi.encodeCall(PSTCore.claim, (empty));
        assertSameAtWalletGas(member, address(nft), data);

        // Model a code-bearing claimant at the sole eligible address, keeping the production root.
        vm.etch(member, type(ReceiptWallet).runtimeCode);
        assertSameAtWalletGas(member, address(nft), data);
        require(!nft.claimed(member) && nft.totalSupply() == 0 && ReceiptWallet(member).receipt() == 0, "snapshot");

        vm.prank(member);
        nft.claim(empty);
        require(ReceiptWallet(member).receipt() == keccak256(abi.encode(member, address(0), 1, bytes(""))), "mint hook");
        require(nft.ownerOf(1) == member && nft.claimed(member), "mint");
    }

    function testWrongMintSelectorRollsBackAndAllowsRetry() public {
        vm.etch(member, type(ReceiptWallet).runtimeCode);
        ReceiptWallet wallet = ReceiptWallet(member);
        wallet.setReply(ReceiptWallet.Reply.WrongSelector);
        vm.expectRevert(abi.encodeWithSelector(IERC721Errors.ERC721InvalidReceiver.selector, member));
        vm.prank(member);
        nft.claim(empty);
        require(!nft.claimed(member) && nft.totalSupply() == 0 && nft.balanceOf(member) == 0, "claim consumed");
        require(wallet.receipt() == 0, "callback persisted");

        wallet.setReply(ReceiptWallet.Reply.Accept);
        vm.prank(member);
        nft.claim(empty);
        require(nft.ownerOf(1) == member && nft.totalSupply() == 1 && wallet.receipt() != 0, "retry");
    }

    function _mintAndApprove() private {
        vm.prank(member);
        nft.claim(empty);
        vm.prank(member);
        nft.approve(SPENDER, 1);
    }

    function testApprovedSafeTransferAtWalletGas() public {
        _mintAndApprove();
        ReceiptWallet wallet = new ReceiptWallet();
        assertSameAtWalletGas(
            SPENDER,
            address(nft),
            abi.encodeWithSignature("safeTransferFrom(address,address,uint256)", member, wallet, 1)
        );
        require(nft.getApproved(1) == SPENDER && wallet.receipt() == 0, "snapshot");
        vm.prank(SPENDER);
        nft.safeTransferFrom(member, address(wallet), 1);
        require(wallet.receipt() == keccak256(abi.encode(SPENDER, member, 1, bytes(""))), "transfer hook");
        require(nft.ownerOf(1) == address(wallet) && nft.getApproved(1) == address(0), "transfer");
    }

    function testOperatorSafeTransferWithDataAtWalletGas() public {
        ReceiptWallet wallet = new ReceiptWallet();
        bytes memory payload = abi.encode(member, type(uint256).max, hex"0001ff");
        vm.prank(member);
        nft.claim(empty);
        vm.prank(member);
        nft.setApprovalForAll(SPENDER, true);
        assertSameAtWalletGas(
            SPENDER,
            address(nft),
            abi.encodeWithSignature("safeTransferFrom(address,address,uint256,bytes)", member, wallet, 1, payload)
        );
        require(nft.ownerOf(1) == member && wallet.receipt() == 0, "snapshot");
        vm.prank(SPENDER);
        nft.safeTransferFrom(member, address(wallet), 1, payload);
        require(wallet.receipt() == keccak256(abi.encode(SPENDER, member, 1, payload)), "payload");
        require(nft.ownerOf(1) == address(wallet) && nft.isApprovedForAll(member, SPENDER), "operator");
    }

    function testRejectedSafeTransfersRestoreApprovalAndUndoNestedTransfer() public {
        _mintAndApprove();
        ReceiptWallet wallet = new ReceiptWallet();
        bytes32 original = keccak256(bytes(nft.tokenURI(1)));

        // No receiver function. The empty revert is translated to the standard error.
        vm.expectRevert(abi.encodeWithSelector(IERC721Errors.ERC721InvalidReceiver.selector, address(this)));
        vm.prank(SPENDER);
        nft.safeTransferFrom(member, address(this), 1);

        wallet.setReply(ReceiptWallet.Reply.ForwardThenRefuse);
        vm.expectRevert(abi.encodeWithSelector(ReceiptWallet.Refused.selector, 1));
        vm.prank(SPENDER);
        nft.safeTransferFrom(member, address(wallet), 1, "forward");
        require(nft.ownerOf(1) == member && nft.getApproved(1) == SPENDER, "approval lost");
        require(
            nft.balanceOf(member) == 1 && nft.balanceOf(address(wallet)) == 0 && nft.balanceOf(SPENDER) == 0, "balances"
        );
        require(keccak256(bytes(nft.tokenURI(1))) == original && wallet.receipt() == 0, "rollback");

        wallet.setReply(ReceiptWallet.Reply.Accept);
        vm.prank(SPENDER);
        nft.safeTransferFrom(member, address(wallet), 1, "retry");
        require(nft.ownerOf(1) == address(wallet) && nft.getApproved(1) == address(0), "retry");
        require(nft.totalSupply() == 1 && nft.claimed(member) && !nft.claimed(address(wallet)), "claim state");
    }
}
