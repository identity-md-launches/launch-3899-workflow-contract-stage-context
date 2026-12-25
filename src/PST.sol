// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {ERC721} from "@openzeppelin/contracts/token/ERC721/ERC721.sol";
import {IERC165} from "@openzeppelin/contracts/interfaces/IERC165.sol";
import {IERC2981} from "@openzeppelin/contracts/interfaces/IERC2981.sol";
import {IERC4906} from "@openzeppelin/contracts/interfaces/IERC4906.sol";
import {Base64} from "@openzeppelin/contracts/utils/Base64.sol";
import {Strings} from "@openzeppelin/contracts/utils/Strings.sol";

/// @dev Only the test harness supplies a different root.
abstract contract PSTCore is IERC4906, ERC721, IERC2981 {
    error WrongChain();
    error AlreadyClaimed();
    error InvalidProof();
    error SoldOut();

    address public immutable treasury = 0x4e0fA57Bde726079356537E2F34d671E9F41ADbc;
    bytes32 public immutable merkleRoot;
    uint256 public constant MAX_SUPPLY = 28;
    uint256 public totalSupply;
    mapping(address => bool) public claimed;

    constructor(bytes32 root) ERC721("Personal Superposition Token (P$T)", "PST") {
        if (block.chainid != 11155111) revert WrongChain();
        merkleRoot = root;
    }

    function supportsInterface(bytes4 id) public view override(ERC721, IERC165) returns (bool) {
        return id == 0x49064906 || id == type(IERC2981).interfaceId || super.supportsInterface(id);
    }

    function royaltyInfo(uint256, uint256 salePrice) external view override returns (address, uint256) {
        return (treasury, salePrice / 50);
    }

    /// @notice Membership is independent of claim state and remaining supply.
    function isAllowed(address account, bytes32[] calldata proof) public view returns (bool) {
        bytes32 node = keccak256(abi.encodePacked(account));
        for (uint256 i; i < proof.length; ++i) {
            bytes32 sibling = proof[i];
            node = node < sibling ? keccak256(abi.encode(node, sibling)) : keccak256(abi.encode(sibling, node));
        }
        return node == merkleRoot;
    }

    function claim(bytes32[] calldata proof) external {
        if (claimed[msg.sender]) revert AlreadyClaimed();
        if (totalSupply >= MAX_SUPPLY) revert SoldOut();
        if (!isAllowed(msg.sender, proof)) revert InvalidProof();
        claimed[msg.sender] = true;
        uint256 id = ++totalSupply;
        _safeMint(msg.sender, id);
    }

    function _update(address to, uint256 id, address auth) internal override returns (address from) {
        from = super._update(to, id, auth);
        if (from != address(0) && from != to) emit MetadataUpdate(id);
    }

    function tokenURI(uint256 id) public view override returns (string memory) {
        address holder = ownerOf(id);
        (string memory tileId, string memory label) = _piece(id);
        string memory words = id <= 5 ? "[]" : string.concat('["', label, '"]');
        bytes memory json = bytes(
            string.concat(
                '{"name":"',
                label,
                '","tile":"',
                label,
                '","tile_id":"',
                tileId,
                '","words":',
                words,
                ',"place_value":1,"$PLACE":1,"holder_address":"',
                Strings.toHexString(holder),
                '","bound_key":null}'
            )
        );
        return string.concat("data:application/json;base64,", Base64.encode(json));
    }

    function _piece(uint256 id) private pure returns (string memory, string memory) {
        if (id == 1) return ("aperiodic-01", "Penrose kite");
        if (id == 2) return ("aperiodic-02", "Penrose dart");
        if (id == 3) return ("aperiodic-03", "Pinwheel");
        if (id == 4) return ("aperiodic-04", "ein-monotile");
        if (id == 5) return ("aperiodic-05", "loop-tile");
        uint256 number = id - 4;
        string memory label = string.concat(number < 10 ? "eintile-0" : "eintile-", Strings.toString(number));
        return (label, label);
    }
}

contract PST is PSTCore {
    constructor() PSTCore(0x2d28386345be0603e2ca44176202d283b31533202b8070b80db670540dea8bb8) {}
}
