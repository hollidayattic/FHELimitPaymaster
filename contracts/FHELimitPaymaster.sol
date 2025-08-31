// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

/* Zama FHE official */
import { FHE, ebool, euint8, euint64, externalEuint64 } from "@fhevm/solidity/lib/FHE.sol";
/* Network config (change if you deploy elsewhere) */
import { SepoliaConfig } from "@fhevm/solidity/config/ZamaConfig.sol";

/**
 * @title FHELimitPaymaster
 * @notice Private daily/monthly spending limits with homomorphic enforcement.
 *         Users set encrypted limits; contract keeps encrypted usage counters.
 *         On each spend check, it publishes ONLY an allow/deny flag (ebool),
 *         never revealing raw limits or balances.
 *
 * Integration note:
 * - This is the privacy core. To wire it into ERC-4337, call `checkAndConsume`
 *   from your Paymaster/EntryPoint flow, passing the cost as an encrypted value.
 */
contract FHELimitPaymaster is SepoliaConfig {
    /* ───────────────────────────
       Per-user private state
       ─────────────────────────── */
    struct UserState {
        // Limits (encrypted). Presence flags are plaintext to simplify branching.
        euint64 dailyLimit;
        bool    hasDaily;

        euint64 monthlyLimit;       // 30-day rolling window
        bool    hasMonthly;

        // Usage counters (encrypted)
        euint64 usedDaily;
        euint64 usedMonthly;

        // Period keys
        uint32  dayKey;             // floor(timestamp / 1 days)
        uint32  monthKey;           // floor(timestamp / 30 days)

        // Last published decision (for UI to fetch)
        ebool   lastDecision;
        bool    hasDecision;
    }

    mapping(address => UserState) private _u;

    /* ───────────────────────────
       Events
       ─────────────────────────── */
    event DailyLimitSet(address indexed user, bytes32 limitHandle);
    event MonthlyLimitSet(address indexed user, bytes32 limitHandle);
    event UsageRolled(address indexed user, uint32 newDayKey, uint32 newMonthKey);
    event SpendChecked(
        address indexed user,
        bytes32 spendHandle,
        bytes32 decisionHandle,
        uint32 dayKey,
        uint32 monthKey
    );

    /* ───────────────────────────
       Constants / helpers
       ─────────────────────────── */
    uint32 public constant DAY_SECONDS   = 1 days;
    uint32 public constant MONTH_SECONDS = 30 days; // rolling 30-day window

    function version() external pure returns (string memory) {
        return "FHELimitPaymaster/1.0.0";
    }

    /* ───────────────────────────
       Limits API (per msg.sender)
       Values are encrypted off-chain via Relayer SDK.
       ─────────────────────────── */

    /// @notice Set/replace the encrypted daily limit for msg.sender.
    function setDailyLimit(externalEuint64 limitExt, bytes calldata proof) external {
        euint64 lim = FHE.fromExternal(limitExt, proof);

        UserState storage s = _u[msg.sender];
        s.dailyLimit = lim;
        s.hasDaily = true;

        // allow contract to reuse ciphertext across transactions
        FHE.allowThis(s.dailyLimit);

        // initialize counters if first time
        if (s.dayKey == 0 && s.monthKey == 0) {
            s.usedDaily   = FHE.asEuint64(0);
            s.usedMonthly = FHE.asEuint64(0);
            s.dayKey   = _currentDayKey();
            s.monthKey = _currentMonthKey();
            FHE.allowThis(s.usedDaily);
            FHE.allowThis(s.usedMonthly);
        }

        emit DailyLimitSet(msg.sender, FHE.toBytes32(lim));
    }

    /// @notice Set/replace the encrypted 30-day rolling monthly limit for msg.sender.
    function setMonthlyLimit(externalEuint64 limitExt, bytes calldata proof) external {
        euint64 lim = FHE.fromExternal(limitExt, proof);

        UserState storage s = _u[msg.sender];
        s.monthlyLimit = lim;
        s.hasMonthly = true;

        FHE.allowThis(s.monthlyLimit);

        if (s.dayKey == 0 && s.monthKey == 0) {
            s.usedDaily   = FHE.asEuint64(0);
            s.usedMonthly = FHE.asEuint64(0);
            s.dayKey   = _currentDayKey();
            s.monthKey = _currentMonthKey();
            FHE.allowThis(s.usedDaily);
            FHE.allowThis(s.usedMonthly);
        }

        emit MonthlyLimitSet(msg.sender, FHE.toBytes32(lim));
    }

    /* ───────────────────────────
       Core: check & (conditionally) consume usage
       - Input: encrypted spend value (gas/wei or abstract units).
       - Output: encrypted ebool allow/deny (publicly decryptable).
       - Side effects: updates encrypted counters if allowed.
       ─────────────────────────── */
    function checkAndConsume(
        externalEuint64 spendExt,
        bytes calldata proof
    ) external returns (ebool allowCt)
    {
        require(proof.length > 0, "Empty proof");
        UserState storage s = _u[msg.sender];
        require(s.hasDaily || s.hasMonthly, "No limits set");

        // Roll periods if needed (plaintext time keys)
        _rollIfNeeded(s, msg.sender);

        // Deserialize spend
        euint64 spend = FHE.fromExternal(spendExt, proof);
        bytes32 spendH = FHE.toBytes32(spend);

        // DAILY: sum & compare if daily limit exists
        ebool dailyOk;
        euint64 dailySum; // only valid if hasDaily
        if (s.hasDaily) {
            dailySum = FHE.add(s.usedDaily, spend);
            dailyOk  = FHE.le(dailySum, s.dailyLimit); // (used + spend) <= limit
        } else {
            // if no daily limit, treat daily check as true
            dailyOk = _true();
        }

        // MONTHLY: sum & compare if monthly limit exists
        ebool monthlyOk;
        euint64 monthlySum; // only valid if hasMonthly
        if (s.hasMonthly) {
            monthlySum = FHE.add(s.usedMonthly, spend);
            monthlyOk  = FHE.le(monthlySum, s.monthlyLimit);
        } else {
            monthlyOk = _true();
        }

        // Final allow = dailyOk AND monthlyOk
        ebool allowBoth = FHE.and(dailyOk, monthlyOk);

        // Conditionally update encrypted usage (only where limit exists)
        if (s.hasDaily) {
            euint64 newDaily = FHE.select(allowBoth, dailySum, s.usedDaily);
            FHE.allowThis(newDaily);
            s.usedDaily = newDaily;
        }
        if (s.hasMonthly) {
            euint64 newMonthly = FHE.select(allowBoth, monthlySum, s.usedMonthly);
            FHE.allowThis(newMonthly);
            s.usedMonthly = newMonthly;
        }

        // Publish ONLY the allow/deny flag
        FHE.allowThis(allowBoth);
        FHE.allow(allowBoth, msg.sender);
        FHE.makePubliclyDecryptable(allowBoth);

        s.lastDecision = allowBoth;
        s.hasDecision = true;

        emit SpendChecked(msg.sender, spendH, FHE.toBytes32(allowBoth), s.dayKey, s.monthKey);
        return allowBoth;
    }

    /* ───────────────────────────
       Views (no FHE ops inside): return handles or plaintext keys
       ─────────────────────────── */

    /// @notice Handle for the last decision (publicly decryptable).
    function getLastDecisionHandle(address user) external view returns (bytes32) {
        UserState storage s = _u[user];
        if (!s.hasDecision) return bytes32(0);
        return FHE.toBytes32(s.lastDecision);
    }

    /// @notice Return current plaintext period keys for a user (0 if never initialized).
    function getPeriodKeys(address user) external view returns (uint32 dayKey, uint32 monthKey) {
        UserState storage s = _u[user];
        return (s.dayKey, s.monthKey);
    }

    /// @notice Raw handles (debug): these are NOT publicly decryptable unless explicitly allowed elsewhere.
    function getHandles(address user)
        external
        view
        returns (bytes32 dailyLimitH, bytes32 monthlyLimitH, bytes32 usedDailyH, bytes32 usedMonthlyH)
    {
        UserState storage s = _u[user];
        dailyLimitH   = s.hasDaily   ? FHE.toBytes32(s.dailyLimit)   : bytes32(0);
        monthlyLimitH = s.hasMonthly ? FHE.toBytes32(s.monthlyLimit) : bytes32(0);
        usedDailyH    = (s.dayKey != 0)   ? FHE.toBytes32(s.usedDaily)   : bytes32(0);
        usedMonthlyH  = (s.monthKey != 0) ? FHE.toBytes32(s.usedMonthly) : bytes32(0);
    }

    /* ───────────────────────────
       Internal helpers
       ─────────────────────────── */

    function _currentDayKey() private view returns (uint32) {
        return uint32(block.timestamp / DAY_SECONDS);
    }

    function _currentMonthKey() private view returns (uint32) {
        return uint32(block.timestamp / MONTH_SECONDS);
    }

    function _rollIfNeeded(UserState storage s, address user) private {
        uint32 dNow = _currentDayKey();
        uint32 mNow = _currentMonthKey();

        bool rolled = false;

        if (s.dayKey == 0 && s.monthKey == 0) {
            // First-time init if user skipped setters ordering
            s.usedDaily   = FHE.asEuint64(0);
            s.usedMonthly = FHE.asEuint64(0);
            FHE.allowThis(s.usedDaily);
            FHE.allowThis(s.usedMonthly);
            s.dayKey = dNow;
            s.monthKey = mNow;
            rolled = true;
        } else {
            if (dNow != s.dayKey) {
                s.usedDaily = FHE.asEuint64(0);
                FHE.allowThis(s.usedDaily);
                s.dayKey = dNow;
                rolled = true;
            }
            if (mNow != s.monthKey) {
                s.usedMonthly = FHE.asEuint64(0);
                FHE.allowThis(s.usedMonthly);
                s.monthKey = mNow;
                rolled = true;
            }
        }

        if (rolled) {
            emit UsageRolled(user, s.dayKey, s.monthKey);
        }
    }

    // ebool constants via equality tricks (since we don't rely on global plaintext -> ebool)
    function _true() private returns (ebool) {
        return FHE.eq(FHE.asEuint8(1), FHE.asEuint8(1));
    }
    function _false() private returns (ebool) {
        return FHE.eq(FHE.asEuint8(1), FHE.asEuint8(0));
    }
}
