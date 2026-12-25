// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {PST, PSTCore} from "../src/PST.sol";
import {Fixture, Vm} from "./PST.t.sol";
import {IERC721Errors} from "@openzeppelin/contracts/interfaces/draft-IERC6093.sol";

/// @dev Model the production singleton. Only the original claimant can ever mint. The current
/// holder, per-token spender and each account's operators can all change independently.
contract SingletonHandler {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));
    PST private immutable nft;
    address[4] private actors;

    address private holder;
    address private spender;
    mapping(address => mapping(address => bool)) private operators;
    string private failure;

    constructor(PST collection, address member) {
        nft = collection;
        actors = [member, address(0xB0B), address(0xCAFE), address(0xA11CE)];
    }

    // Foundry may discard handler reverts. Record any unexpected outcome for the invariant.
    // All model updates use the predicted outcome, independently of PST's return data and views.
    function _send(address sender, bytes memory data, bytes4 expectedError) private {
        vm.prank(sender);
        (bool ok, bytes memory result) = address(nft).call(data);
        if (expectedError == bytes4(0)) {
            if (!ok) failure = "valid call reverted";
        } else if (ok) {
            failure = "invalid call succeeded";
        } else if (bytes4(result) != expectedError) {
            failure = "unexpected revert";
        }
    }

    function claim(bool asMember, uint8 seed) external {
        address caller = asMember ? actors[0] : actors[1 + seed % 3];
        bytes32[] memory proof = new bytes32[](seed % 4 == 3 ? 1 : 0);
        bytes4 error;
        if (asMember && holder != address(0)) error = PSTCore.AlreadyClaimed.selector;
        else if (!asMember || proof.length != 0) error = PSTCore.InvalidProof.selector;

        _send(caller, abi.encodeCall(nft.claim, (proof)), error);
        if (error == bytes4(0)) holder = caller;
    }

    function setOperator(uint8 ownerSeed, uint8 operatorSeed, bool enabled) external {
        uint256 index = ownerSeed % actors.length;
        address owner = actors[index];
        address operator = actors[(index + 1 + operatorSeed % 3) % actors.length];
        _send(owner, abi.encodeCall(nft.setApprovalForAll, (operator, enabled)), bytes4(0));
        operators[owner][operator] = enabled;
    }

    function approve(bool asHolder, uint8 callerSeed, uint8 spenderSeed) external {
        address caller = asHolder && holder != address(0) ? holder : actors[callerSeed % actors.length];
        address next = actors[spenderSeed % actors.length];
        if (next == holder) next = address(0); // Explicit revocation
        bytes4 error;
        if (holder == address(0)) error = IERC721Errors.ERC721NonexistentToken.selector;
        else if (caller != holder && !operators[holder][caller]) error = IERC721Errors.ERC721InvalidApprover.selector;

        _send(caller, abi.encodeCall(nft.approve, (next, 1)), error);
        if (error == bytes4(0)) spender = next;
    }

    function move(uint8 role, uint8 callerSeed, uint8 toSeed, uint8 method) external {
        address from = holder == address(0) ? actors[0] : holder;
        address caller = actors[callerSeed % actors.length];
        if (role % 4 == 0) caller = from;
        if (role % 4 == 1 && spender != address(0)) caller = spender;
        address to = actors[toSeed % actors.length];

        bytes4 error;
        if (holder == address(0)) {
            error = IERC721Errors.ERC721NonexistentToken.selector;
        } else if (caller != holder && caller != spender && !operators[holder][caller]) {
            error = IERC721Errors.ERC721InsufficientApproval.selector;
        }

        bytes memory data;
        if (method % 3 == 0) {
            data = abi.encodeCall(nft.transferFrom, (from, to, 1));
        } else if (method % 3 == 1) {
            data = abi.encodeWithSignature("safeTransferFrom(address,address,uint256)", from, to, 1);
        } else {
            data = abi.encodeWithSignature("safeTransferFrom(address,address,uint256,bytes)", from, to, 1, hex"ff");
        }
        _send(caller, data, error);
        if (error == bytes4(0)) {
            holder = to;
            spender = address(0); // Also cleared on self-transfer
        }
    }

    function checkModel() external view {
        require(bytes(failure).length == 0, failure);
        bool minted = holder != address(0);
        require(nft.totalSupply() == (minted ? 1 : 0), "singleton supply");
        require(address(nft).balance == 0, "ETH retained");
        if (minted) {
            require(nft.ownerOf(1) == holder, "owner");
            require(nft.getApproved(1) == spender, "token approval");
        }
        (bool exists,) = address(nft).staticcall(abi.encodeCall(nft.ownerOf, (minted ? 2 : 1)));
        require(!exists, "unexpected next ID");

        for (uint256 i; i < actors.length; ++i) {
            address who = actors[i];
            require(nft.isAllowed(who, new bytes32[](0)) == (i == 0), "membership changed");
            require(nft.claimed(who) == (minted && i == 0), "claim followed ownership");
            require(nft.balanceOf(who) == (who == holder ? 1 : 0), "holder balance");
            for (uint256 j; j < actors.length; ++j) {
                address operator = actors[j];
                require(nft.isApprovedForAll(who, operator) == operators[who][operator], "operator scope");
            }
        }
    }
}

contract PSTSingletonInvariantTest is Fixture {
    SingletonHandler private handler;

    function setUp() public override {
        super.setUp();
        handler = new SingletonHandler(new PST(), MEMBER);
    }

    function targetContracts() public view returns (address[] memory targets) {
        targets = new address[](1);
        targets[0] = address(handler);
    }

    /// forge-config: default.invariant.runs = 96
    /// forge-config: default.invariant.depth = 64
    function invariant_singletonRightsAndBalancesMatchHistory() public view {
        handler.checkModel();
    }
}
