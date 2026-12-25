// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {Vm} from "../PST.t.sol";
import {Cheats} from "../PSTLaunch.t.sol";

interface WalletVm is Vm {
    function snapshotState() external returns (uint256);
    function revertToState(uint256 snapshot) external returns (bool);
    function revertToStateAndDelete(uint256 snapshot) external returns (bool);
    function recordLogs() external;
    function getRecordedLogs() external returns (Cheats.Log[] memory);
    function etch(address account, bytes calldata code) external;
}

/// @dev The repository uses direct cheatcode interfaces. Supply the subset of Test needed by WalletGas.
abstract contract WalletGasBase {
    WalletVm internal constant vm = WalletVm(address(uint160(uint256(keccak256("hevm cheat code")))));

    function assertTrue(bool condition, string memory message) internal pure {
        require(condition, message);
    }

    function assertEq(bytes memory a, bytes memory b, string memory message) internal pure {
        require(keccak256(a) == keccak256(b), message);
    }

    function assertEq(bytes32 a, bytes32 b, string memory message) internal pure {
        require(a == b, message);
    }
}
