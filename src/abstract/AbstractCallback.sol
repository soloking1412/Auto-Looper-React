// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import "./AbstractPayer.sol";
import "../interfaces/ISubscriptionService.sol";

abstract contract AbstractCallback is AbstractPayer {
    address public rvm_id;
    
    modifier rvmIdOnly(address _rvm_id) {
        require(rvm_id == address(0) || rvm_id == _rvm_id, "Authorized RVM ID only");
        _;
    }

    constructor(address _callback_sender) {
        rvm_id = msg.sender;
        vendor = IPayable(payable(_callback_sender));
        addAuthorizedSender(_callback_sender);
    }
}
