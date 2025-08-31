# FHELimitPaymaster — Invisible Daily/Monthly Limits (ZAMA FHEVM)

> A privacy-first paymaster core on **ZAMA FHEVM**. Users set **encrypted** daily and rolling monthly limits; on each request the contract updates encrypted usage and publishes **only a public allow/deny flag**. Exact limits and usage never leak.


---

## ✨ Overview

**FHELimitPaymaster** enforces invisible spending limits (e.g., gas budgets or abstract units). Residents/users encrypt inputs via the **official ZAMA Relayer SDK**; the contract keeps encrypted counters and compares them homomorphically to encrypted limits. The only publicly readable output is a boolean **ALLOW/DENY**.

* **Deployed (Sepolia):** `0x257DaCF768854464B91A7B36A71cD232Ee37Cc61`
---

## 🧠 How it Works

* **Limits:** per-user **daily** and **30‑day rolling monthly** limits stored as `euint64`.
* **Usage:** per-user encrypted counters for daily/monthly usage.
* **Decision:** `checkAndConsume(spend)` computes `(used + spend) <= limit` under FHE and publishes only an **encrypted `ebool`** made **publicly decryptable** (for UI display). If allowed, the encrypted counters are updated.
* **Rollover:** counters reset automatically when `dayKey` or `monthKey` changes.

> Built only with the official ZAMA Solidity library:
> `import { FHE, ebool, euint64, externalEuint64 } from "@fhevm/solidity/lib/FHE.sol"`

---

## 🔑 Main Features

* Encrypted per-user **daily** and **monthly (30‑day)** limits.
* Encrypted **usage counters** with automatic period rollovers.
* Single decision surface: **ALLOW / DENY** (publicly decryptable), no numeric leak.
* Minimal UI that runs as a **static page** (ethers v6 + Relayer SDK via CDN).

---

## 🖥️ Frontend

The UI lives at **`frontend/public/index.html`** and uses:

* **ethers v6** for chain calls
* **ZAMA Relayer SDK** for encryption & decryption

### What you can do

1. **Connect** MetaMask (auto-switch to **Sepolia**).
2. **Set Daily / Monthly Limits** (encrypted client-side via Relayer SDK).
3. **Check & Consume** a spend amount (encrypted). The UI decodes only the ALLOW/DENY label via `publicDecrypt`.

---

## 🧩 Contract API (high-level)

* `setDailyLimit(externalEuint64 limitExt, bytes proof)`
* `setMonthlyLimit(externalEuint64 limitExt, bytes proof)`
* `checkAndConsume(externalEuint64 spendExt, bytes proof) → ebool` *(returned as bytes32 handle)*
* `getLastDecisionHandle(address user) → bytes32` *(publicly decryptable, ALLOW/DENY)*
* `getPeriodKeys(address user) → (uint32 dayKey, uint32 monthKey)`
* `getHandles(address user) → (bytes32 dailyLimitH, monthlyLimitH, usedDailyH, usedMonthlyH)` *(debug handles; not publicly decryptable by default)*

> ACL: `FHE.allowThis` on persistent ciphertexts; `FHE.makePubliclyDecryptable` **only** for the decision flag; optional `FHE.allow(flag, msg.sender)`.

---

## ⚙️ Installation / Run (Frontend Only)

**Prerequisites**

* Node.js ≥ 18 (for serving the static page)
* MetaMask on desktop, **Sepolia** network

**1) Clone**

```bash
git clone https://github.com/<OWNER>/<REPO>.git
cd <REPO>
```

**2) Serve the static page**

```bash
# Using `serve`
npx serve frontend/public -p 5173
# Or using `http-server`
npx http-server frontend/public -p 5173 -c-1
```

Open [http://localhost:5173](http://localhost:5173) and click **Connect Wallet**.

**3) Configuration (if needed)**
If you redeploy or self‑host the relayer, update constants in `frontend/public/index.html`:

```js
const CONTRACT_ADDRESS = "0x257DaCF768854464B91A7B36A71cD232Ee37Cc61";
const RELAYER_URL = "https://relayer.testnet.zama.cloud";
const GATEWAY_URL = "https://gateway.sepolia.zama.ai/";
const KMS_ADDRESS = "0x1364cBBf2cDF5032C47d8226a6f6FBD2AFCDacAC";
```

---

## 🔐 Relayer SDK Flow (used by the UI)

```js
// 1) Encrypt a uint64 input
const buf = relayer.createEncryptedInput(CONTRACT_ADDRESS, userAddress);
buf.add64(BigInt(value));
const { handles, inputProof } = await buf.encrypt();

// 2) Call contract with ciphertext + proof
await contract.setDailyLimit(handles[0], inputProof);
// or
await contract.checkAndConsume(handles[0], inputProof);

// 3) Decrypt public decision flag
const out = await relayer.publicDecrypt([decisionHandle]);
```

---

## 🧪 Smoke Test

* [ ] Connects to **Sepolia** and detects KMS / contract
* [ ] Saves encrypted **Daily** and **Monthly** limits
* [ ] `checkAndConsume` updates counters only when **ALLOW**
* [ ] UI shows **ALLOW/DENY** via public decrypt
* [ ] Period keys change across day/month boundaries

---

## 🛠️ (Optional) Contract Dev Notes

If you modify and redeploy:

* Avoid FHE ops in `view/pure` functions; return ciphertext **handles** instead.
* Enable IR + optimizer to reduce stack pressure:

```ts
// hardhat.config.ts
solidity: {
  version: "0.8.24",
  settings: { optimizer: { enabled: true, runs: 200 }, viaIR: true },
}
```

---

## 📥 Download

* **Repository (ZIP):**
  `https://github.com/<OWNER>/<REPO>/archive/refs/heads/main.zip`
* **Direct UI file:**
  `https://raw.githubusercontent.com/<OWNER>/<REPO>/main/frontend/public/index.html`

> Replace `<OWNER>/<REPO>` with your GitHub namespace. Once pushed, both links become clickable.

---

## 📚 References

* ZAMA FHEVM Solidity Guides — Operations: [https://docs.zama.ai/protocol/solidity-guides/smart-contract/operations/](https://docs.zama.ai/protocol/solidity-guides/smart-contract/operations/)

---

## 📄 License

MIT (or your preferred OSS license).
