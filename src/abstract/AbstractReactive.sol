// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import "./AbstractPayer.sol";
import "../interfaces/IReactive.sol";
import "../interfaces/ISubscriptionService.sol";

abstract contract AbstractReactive is AbstractPayer, IReactive {
    ISystemContract internal constant SERVICE_ADDR = 
        ISystemContract(payable(0x0000000000000000000000000000000000fffFfF));
    
    ISystemContract internal service;
    bool internal vm;

    uint256 internal constant REACTIVE_IGNORE = 0xa65f96fc951c35ead38878e0f0b7a3c744a6f5ccc1476b313353ce31712313ad;

    modifier vmOnly() {
        require(vm, "VM only");
        _;
    }

    modifier rnOnly() {
        require(!vm, "RN only");
        _;
    }

    constructor() {
        vendor = IPayable(payable(address(SERVICE_ADDR)));
        service = SERVICE_ADDR;
        addAuthorizedSender(address(SERVICE_ADDR));
        detectVm();
    }

    function detectVm() internal {
        uint256 size;
        assembly {
            size := extcodesize(0x0000000000000000000000000000000000fffFfF)
        }
        vm = size == 0;
    }
}
