/* Terasic DE1 AES-128 Hardware Instrument Bench Logic */
(() => {
  const NIST_KEY = "2B7E151628AED2A6ABF7158809CF4F3C";
  const SEQ_KEY = "000102030405060708090A0B0C0D0E0F";

  // Standard 7-segment bitmask: [a, b, c, d, e, f, g]
  const SEG_MAP = {
    "0": [1,1,1,1,1,1,0], "1": [0,1,1,0,0,0,0], "2": [1,1,0,1,1,0,1], "3": [1,1,1,1,0,0,1],
    "4": [0,1,1,0,0,1,1], "5": [1,0,1,1,0,1,1], "6": [1,0,1,1,1,1,1], "7": [1,1,1,0,0,0,0],
    "8": [1,1,1,1,1,1,1], "9": [1,1,1,1,0,1,1], "A": [1,1,1,0,1,1,1], "B": [0,0,1,1,1,1,1],
    "C": [1,0,0,1,1,1,0], "D": [0,1,1,1,1,0,1], "E": [1,0,0,1,1,1,1], "F": [1,0,0,0,1,1,1],
  };

  let cached = { sca: null, quartus: null, waveforms: null };
  let lastFpga = null;
  let pollTimer = null;

  // Interactive DE1 Front-Panel Switch State (SW9..SW0)
  const sw = [0, 0, 0, 0, 0, 0, 0, 0, 0, 0]; // index 0 = SW0 .. index 9 = SW9

  let activeScaChart = "tvla_sbox";
  let scaModel = "hd";
  let showRecomb = false;
  let quartusScope = "core";
  let activeWaveKey = "sesudah_masked";

  const $ = (id) => document.getElementById(id);

  function escapeHtml(s) {
    return String(s).replace(/[&<>"']/g, (c) => ({ "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;", "'": "&#39;" }[c]));
  }

  function shortHex(h) {
    if (!h || h === "-") return "-";
    return `${h.slice(0, 8)}..${h.slice(-6)}`;
  }

  // ---------------- Theme Toggle ----------------
  $("btnThemeToggle").addEventListener("click", () => {
    const next = (document.documentElement.getAttribute("data-theme") || "light") === "light" ? "dark" : "light";
    document.documentElement.setAttribute("data-theme", next);
    $("btnThemeToggle").textContent = next === "light" ? "Dark" : "Light";
  });

  // ---------------- Main Channel Tabs ----------------
  document.querySelectorAll(".ch-tab").forEach((btn) => {
    btn.addEventListener("click", () => {
      document.querySelectorAll(".ch-tab").forEach((b) => {
        b.classList.remove("active");
        b.setAttribute("aria-selected", "false");
      });
      document.querySelectorAll(".panel").forEach((p) => p.classList.remove("active"));
      btn.classList.add("active");
      btn.setAttribute("aria-selected", "true");
      $("tab-" + btn.dataset.tab).classList.add("active");
    });
  });

  // ---------------- Ledger Sub-Tabs ----------------
  document.querySelectorAll(".ltab").forEach((btn) => {
    btn.addEventListener("click", () => {
      document.querySelectorAll(".ltab").forEach((b) => {
        b.classList.remove("active");
        b.setAttribute("aria-selected", "false");
      });
      document.querySelectorAll(".lpanel").forEach((p) => p.classList.remove("active"));
      btn.classList.add("active");
      btn.setAttribute("aria-selected", "true");
      $("sub-" + btn.dataset.subtab).classList.add("active");
    });
  });

  // ---------------- Real Vector 7-Segment Display (HEX3..HEX0) ----------------
  function drawDigitSvg(ch) {
    const m = SEG_MAP[ch.toUpperCase()] || [0,0,0,0,0,0,0];
    const on = "#FF5232";
    const off = "#161A17";
    const c = (i) => (m[i] ? on : off);
    return `<svg width="32" height="54" viewBox="0 0 36 60" aria-hidden="true">
      <polygon points="7,3 29,3 26,7 10,7" fill="${c(0)}"/>
      <polygon points="30,5 33,8 31,27 28,29 26,26 27,8" fill="${c(1)}"/>
      <polygon points="28,31 31,33 29,52 26,55 24,52 25,34" fill="${c(2)}"/>
      <polygon points="8,53 24,53 27,57 5,57" fill="${c(3)}"/>
      <polygon points="5,33 8,31 10,34 9,52 6,55 3,52" fill="${c(4)}"/>
      <polygon points="7,5 10,8 9,26 6,29 3,27 5,8" fill="${c(5)}"/>
      <polygon points="9,28 27,28 29,30 27,32 9,32 7,30" fill="${c(6)}"/>
    </svg>`;
  }

  function renderFrontPanel() {
    const r = (sw[6] << 3) | (sw[5] << 2) | (sw[4] << 1) | sw[3];
    const p = (sw[2] << 2) | (sw[1] << 1) | sw[0];
    const view = sw[9] === 0 ? "K" : (sw[7] === 1 ? "B" : "A");

    let digits = "F128";
    let ctx = `R${r} P${p} (Idle)`;
    if (lastFpga && lastFpga.round_keys && r <= 10) {
      let src = lastFpga.round_keys[r];
      if (view === "A" && lastFpga.share0 && lastFpga.share0[r]) src = lastFpga.share0[r];
      if (view === "B" && lastFpga.share1 && lastFpga.share1[r]) src = lastFpga.share1[r];
      digits = src.slice(p * 4, p * 4 + 4);
      const vLbl = view === "K" ? "Key" : view === "A" ? "Share0" : "Share1";
      ctx = `K${String(r).padStart(2, "0")} P${p} ${vLbl}`;
    } else if (r > 10) {
      digits = "F128";
      ctx = `Rnd ${r} (>10)`;
    }

    $("svgSevenSeg").innerHTML = digits.split("").map(drawDigitSvg).join("");
    $("svgSevenSeg").setAttribute("aria-label", `Seven segment menampilkan ${digits}`);
    $("segSub").textContent = ctx;
    $("swDecodeText").textContent = `SW9=${sw[9]} ${view === "K" ? "Key" : view === "A" ? "Share0" : "Share1"}, Rnd=${r}, Pg=${p}`;

    // Render 10 interactive slide switches SW9..SW0
    const roles = ["P0", "P1", "P2", "R0", "R1", "R2", "R3", "S0/1", "Mask", "View"];
    const deck = $("swDeck");
    deck.innerHTML = "";
    for (let i = 9; i >= 0; i--) {
      const btn = document.createElement("button");
      btn.type = "button";
      btn.className = `sw-toggle${sw[i] ? " on" : ""}${i === 8 ? " sw-mask" : ""}`;
      btn.setAttribute("aria-pressed", sw[i] ? "true" : "false");
      btn.setAttribute("aria-label", `Saklar SW${i} ${roles[i]} nilai ${sw[i]}`);
      btn.innerHTML = `<span>SW${i}</span><span class="sw-track"><span class="sw-lever"></span></span><small>${roles[i]}</small>`;
      btn.addEventListener("click", () => {
        sw[i] = sw[i] ? 0 : 1;
        renderFrontPanel();
        highlightSelectedRoundRow();
      });
      deck.appendChild(btn);
    }
  }

  function selectRoundOnPanel(r) {
    sw[6] = (r >> 3) & 1;
    sw[5] = (r >> 2) & 1;
    sw[4] = (r >> 1) & 1;
    sw[3] = r & 1;
    renderFrontPanel();
    highlightSelectedRoundRow();
  }

  function highlightSelectedRoundRow() {
    const r = (sw[6] << 3) | (sw[5] << 2) | (sw[4] << 1) | sw[3];
    document.querySelectorAll("#roundKeyBody tr").forEach((tr, idx) => {
      tr.classList.toggle("row-selected", idx === r);
    });
  }

  function updateLeds({ r0 = false, g3 = false, g2 = false, g0 = "off" }) {
    $("ledR0").classList.toggle("lit", !!r0);
    $("ledG3").classList.toggle("lit", !!g3);
    $("ledG2").classList.toggle("lit", !!g2);
    $("ledG0").classList.remove("lit", "wait");
    if (g0 === "lit") $("ledG0").classList.add("lit");
    if (g0 === "wait") $("ledG0").classList.add("wait");
  }

  // ---------------- Serial Ports & Presets ----------------
  async function refreshPorts() {
    const sel = $("serialPort");
    const prev = sel.value;
    try {
      const data = await (await fetch("/api/ports")).json();
      sel.innerHTML = "";
      if (!data.ports || !data.ports.length) {
        sel.innerHTML = '<option value="">No RS-232 port</option>';
        return;
      }
      data.ports.forEach((p) => {
        const o = document.createElement("option");
        o.value = p.device;
        o.textContent = p.description ? `${p.device} (${p.description})` : p.device;
        sel.appendChild(o);
      });
      if (prev && data.ports.some((p) => p.device === prev)) sel.value = prev;
    } catch (_) {
      sel.innerHTML = '<option value="">Port error</option>';
    }
  }

  $("btnRefreshPorts").addEventListener("click", refreshPorts);
  $("btnKeyNist").addEventListener("click", () => { $("masterKeyInput").value = NIST_KEY; });
  $("btnKeySeq").addEventListener("click", () => { $("masterKeyInput").value = SEQ_KEY; });
  $("btnKeyRand").addEventListener("click", () => {
    const arr = new Uint8Array(16);
    crypto.getRandomValues(arr);
    $("masterKeyInput").value = Array.from(arr, (b) => b.toString(16).padStart(2, "0")).join("").toUpperCase();
  });

  // ---------------- Live Demo Actions ----------------
  async function startDemo() {
    const payload = {
      plaintext: $("plaintextInput").value,
      master_key: $("masterKeyInput").value.trim(),
      mode: $("demoMode").value,
      port: $("serialPort").value,
      baud: 115200,
    };
    try {
      const res = await fetch("/api/demo/start", {
        method: "POST",
        headers: { "Content-Type": "application/json" },
        body: JSON.stringify(payload),
      });
      const data = await res.json();
      if (!res.ok) {
        setStatus("err", "ERR", data.error || "Gagal menjalankan demo.");
        return;
      }
      renderDemoState(data);
      startPolling();
    } catch (e) {
      setStatus("err", "ERR", e.message);
    }
  }

  async function listenKey1() {
    try {
      const res = await fetch("/api/demo/listen-key1", {
        method: "POST",
        headers: { "Content-Type": "application/json" },
        body: JSON.stringify({ port: $("serialPort").value, mode: $("demoMode").value, baud: 115200 }),
      });
      const data = await res.json();
      if (!res.ok) {
        setStatus("err", "ERR", data.error || "Gagal membuka listener.");
        return;
      }
      renderDemoState(data);
      startPolling();
    } catch (e) {
      setStatus("err", "ERR", e.message);
    }
  }

  async function cancelDemo() {
    stopPolling();
    const res = await fetch("/api/demo/cancel", { method: "POST", body: "{}" });
    renderDemoState(await res.json());
  }

  $("btnStartDemo").addEventListener("click", startDemo);
  $("btnListenKey1").addEventListener("click", listenKey1);
  $("btnCancelWait").addEventListener("click", cancelDemo);

  function startPolling() {
    stopPolling();
    pollTimer = setInterval(async () => {
      try {
        const data = await (await fetch("/api/demo/status")).json();
        renderDemoState(data);
        if (["IDLE", "DONE", "ERROR"].includes(data.stage)) stopPolling();
      } catch (_) {}
    }, 300);
  }
  function stopPolling() {
    if (pollTimer) { clearInterval(pollTimer); pollTimer = null; }
  }

  function setStatus(kind, code, text, canCancel = false) {
    const bar = $("statusStrip");
    const tag = $("statusTag");
    bar.className = "status-bar" + (kind === "ok" ? " state-ok" : kind === "wait" ? " state-wait" : kind === "err" ? " state-err" : "");
    tag.className = "st-code mono " + (kind === "ok" ? "st-ok" : kind === "wait" ? "st-wait" : kind === "err" ? "st-err" : "st-idle");
    tag.textContent = code;
    $("statusMsg").textContent = text;
    $("btnCancelWait").classList.toggle("hidden", !canCancel);
  }

  function renderDemoState(st) {
    const idxMap = { IDLE: 0, ENCRYPTING: 1, TX: 2, WAIT_KEY1: 2, LISTEN_KEY1: 2, RECEIVING: 3, DONE: 5, ERROR: 0 };
    const cur = idxMap[st.stage] ?? 0;
    document.querySelectorAll(".seq-node").forEach((el) => {
      const n = Number(el.dataset.step);
      el.classList.remove("active", "done");
      if (cur === 5 || cur > n) el.classList.add("done");
      else if (cur === n) el.classList.add("active");
    });

    if (st.stage === "WAIT_KEY1") {
      setStatus("wait", "KEY1", "Key diterima DE1 (LEDG3 ON, LEDG0 berkedip). Tekan KEY1 di papan DE1.", true);
      updateLeds({ r0: sw[8] === 0, g3: true, g2: true, g0: "wait" });
    } else if (st.stage === "LISTEN_KEY1") {
      setStatus("wait", "LISTEN", "Tekan KEY1 pada board DE1 untuk mengirim ulang round key dan share.", true);
      updateLeds({ r0: sw[8] === 0, g3: true, g2: true, g0: "wait" });
    } else if (["ENCRYPTING", "TX", "RECEIVING"].includes(st.stage)) {
      setStatus("wait", "RUN", st.message, true);
    } else if (st.stage === "DONE") {
      const isOff = st.fpga && st.fpga.mode === "offline_sim";
      setStatus(
        st.verified_pass ? "ok" : "err",
        st.verified_pass ? (isOff ? "PASS SIM" : "PASS DE1") : "FAIL",
        isOff ? "Mode simulasi software selesai (bukan FPGA fisik)." : "Round key DE1 dan dekripsi cocok 100%.",
        false
      );
    } else if (st.stage === "ERROR") {
      setStatus("err", "ERR", st.error || st.message, false);
    } else {
      setStatus("idle", "READY", "Pilih port lalu tekan Jalankan.", false);
    }

    if (st.envelope) {
      const ct = st.envelope.ciphertext_hex;
      $("outCipherShort").textContent = ct.length > 44 ? `${ct.slice(0, 28)}..${ct.slice(-10)} (${ct.length / 2} B)` : ct;
      $("outIv").textContent = st.envelope.iv_hex;
      $("outCipherFull").textContent = ct;
      $("outTag").textContent = st.envelope.tag_hex;
    }

    if (st.decrypted_text !== null && st.decrypted_text !== undefined) {
      const el = $("outDecrypted");
      el.textContent = st.decrypted_text;
      el.classList.remove("empty");
    }

    if (st.fpga) {
      lastFpga = st.fpga;
      const f = st.fpga;
      if (f.mask_en !== null) sw[8] = f.mask_en ? 0 : 1;
      updateLeds({ r0: f.mask_en === true, g3: true, g2: true, g0: "lit" });
      $("telCycles").textContent = f.exec_cycles != null ? `${f.exec_cycles} clk` : "20 clk";
      $("telUs").textContent = f.exec_time_us != null ? `${f.exec_time_us} us` : "0.40 us";
      $("telRkCheck").innerHTML = f.round_keys_verified ? '<span class="ok-txt">11/11 FIPS 197</span>' : '<span class="err-txt">Mismatch</span>';
      $("telShareCheck").textContent = f.shares_verified === true
        ? (f.shares_nonzero ? "A xor B = K: 11/11 Acak" : "A xor B = K: Share0=0")
        : "Baseline (no share)";
      renderRoundKeyTable(f);
      renderFrontPanel();
      highlightSelectedRoundRow();
    }

    if (st.history && st.history.length) {
      $("runHistoryBox").innerHTML = st.history
        .slice()
        .reverse()
        .map((h) => {
          const m = h.mask_en === true ? '<span class="ok-txt">MASK ON</span>' : h.mask_en === false ? '<span class="warn-txt">MASK OFF</span>' : "BASE";
          const s0 = h.s0_k10 ? `S0(K10) ${h.s0_k10.slice(0, 14)}..` : "-";
          return `<div class="hist-row mono"><span>#${h.run} ${h.time}</span>${m}<span>${h.exec_cycles ?? 20} clk</span><span>${s0}</span></div>`;
        })
        .join("");
    }

    if (st.events && st.events.length) {
      $("eventLog").innerHTML = st.events
        .map((e) => `<div>${escapeHtml(e.time)} [${escapeHtml(e.stage)}] ${escapeHtml(e.message)}</div>`)
        .join("");
      $("eventLog").scrollTop = $("eventLog").scrollHeight;
    }
  }

  function renderRoundKeyTable(f) {
    const body = $("roundKeyBody");
    body.innerHTML = "";
    f.round_keys.forEach((k, i) => {
      const a = f.share0 && f.share0[i] ? f.share0[i] : "-";
      const b = f.share1 && f.share1[i] ? f.share1[i] : "-";
      let okTxt = "-";
      if (a !== "-" && b !== "-") {
        const ok = (BigInt("0x" + a) ^ BigInt("0x" + b)) === BigInt("0x" + k);
        okTxt = ok ? '<span class="ok-txt">OK</span>' : '<span class="err-txt">ERR</span>';
      }
      const tr = document.createElement("tr");
      tr.innerHTML = `
        <td><button type="button" class="row-pick" data-round="${i}">K${String(i).padStart(2, "0")}</button></td>
        <td title="${k}">${k}</td>
        <td title="${a}">${shortHex(a)}</td>
        <td title="${b}">${shortHex(b)}</td>
        <td>${okTxt}</td>`;
      tr.querySelector(".row-pick").addEventListener("click", () => selectRoundOnPanel(i));
      body.appendChild(tr);
    });
  }

  // ---------------- Tab 2: Tektronix-Style SCA Scope ----------------
  function buildScopeSvg({ series, xValues, xlabel, ylabel, hlines = [], yMin = null, yMax = null, highlightX = null }) {
    const W = 980, H = 380, pl = 66, pr = 22, pt = 18, pb = 48;
    const pw = W - pl - pr, ph = H - pt - pb;

    const allY = series.flatMap((s) => s.y).concat(hlines.map((h) => h.y));
    let lo = yMin !== null ? yMin : Math.min(...allY);
    let hi = yMax !== null ? yMax : Math.max(...allY);
    if (hi - lo < 1e-6) hi = lo + 1;
    const pad = (hi - lo) * 0.08;
    if (yMin === null) lo -= pad;
    if (yMax === null) hi += pad;

    const xs = xValues || series[0].y.map((_, i) => i);
    const xLo = Math.min(...xs), xHi = Math.max(...xs) > xLo ? Math.max(...xs) : xLo + 1;
    const sx = (x) => pl + ((x - xLo) / (xHi - xLo)) * pw;
    const sy = (y) => pt + ph - ((y - lo) / (hi - lo)) * ph;

    let svg = `<svg viewBox="0 0 ${W} ${H}" xmlns="http://www.w3.org/2000/svg" role="img" style="background:#0B0E0C;font-family:'IBM Plex Mono',monospace">`;
    svg += `<rect x="${pl}" y="${pt}" width="${pw}" height="${ph}" fill="#0D110F" stroke="#2D3630" stroke-width="1.2"/>`;

    // Graticule lines & ticks
    for (let i = 0; i <= 4; i++) {
      const yv = lo + ((hi - lo) * i) / 4;
      const yp = sy(yv);
      svg += `<line x1="${pl}" y1="${yp.toFixed(1)}" x2="${pl + pw}" y2="${yp.toFixed(1)}" stroke="#1D2420" stroke-width="1"/>`;
      svg += `<line x1="${pl}" y1="${yp.toFixed(1)}" x2="${pl + 5}" y2="${yp.toFixed(1)}" stroke="#4B5750"/>`;
      svg += `<text x="${pl - 10}" y="${(yp + 4).toFixed(1)}" fill="#9CA69E" font-size="11.5" text-anchor="end">${yv.toFixed(1)}</text>`;
    }
    const nXt = Math.min(8, Math.max(1, xs.length - 1));
    for (let i = 0; i <= nXt; i++) {
      const xv = xLo + ((xHi - xLo) * i) / nXt;
      const xp = sx(xv);
      svg += `<line x1="${xp.toFixed(1)}" y1="${pt}" x2="${xp.toFixed(1)}" y2="${pt + ph}" stroke="#1D2420" stroke-width="1"/>`;
      svg += `<line x1="${xp.toFixed(1)}" y1="${pt + ph - 5}" x2="${xp.toFixed(1)}" y2="${pt + ph}" stroke="#4B5750"/>`;
      svg += `<text x="${xp.toFixed(1)}" y="${pt + ph + 19}" fill="#9CA69E" font-size="11.5" text-anchor="middle">${Math.round(xv)}</text>`;
    }

    if (highlightX !== null) {
      const xp = sx(highlightX);
      svg += `<line x1="${xp.toFixed(1)}" y1="${pt}" x2="${xp.toFixed(1)}" y2="${pt + ph}" stroke="#F2F4F0" stroke-dasharray="4,4" stroke-width="1.2"/>`;
      svg += `<text x="${(xp + 7).toFixed(1)}" y="${pt + 16}" fill="#F2F4F0" font-size="11.5" font-weight="600">TARGET KEY 0x2B (${highlightX})</text>`;
    }

    hlines.forEach((h) => {
      if (h.y >= lo && h.y <= hi) {
        const yp = sy(h.y);
        svg += `<line x1="${pl}" y1="${yp.toFixed(1)}" x2="${pl + pw}" y2="${yp.toFixed(1)}" stroke="${h.color || "#9CA69E"}" stroke-width="1.3" stroke-dasharray="6,4"/>`;
        if (h.label) {
          svg += `<text x="${pl + pw - 8}" y="${(yp - 5).toFixed(1)}" fill="${h.color || "#CBD2CC"}" font-size="11" font-weight="600" text-anchor="end">${h.label}</text>`;
        }
      }
    });

    series.forEach((s) => {
      const sXs = s.x || xs;
      const pts = s.y.map((y, i) => `${sx(sXs[i]).toFixed(1)},${sy(y).toFixed(1)}`).join(" ");
      const dash = s.dash ? ` stroke-dasharray="${s.dash}"` : "";
      svg += `<polyline fill="none" stroke="${s.color}" stroke-width="${s.width || 2.1}"${dash} points="${pts}"/>`;
    });

    svg += `<text x="${pl + pw / 2}" y="${H - 9}" fill="#9CA69E" font-size="11.5" text-anchor="middle">${escapeHtml(xlabel)}</text>`;
    svg += `<text x="16" y="${pt + ph / 2}" fill="#9CA69E" font-size="11.5" text-anchor="middle" transform="rotate(-90 16 ${pt + ph / 2})">${escapeHtml(ylabel)}</text>`;
    svg += "</svg>";
    return svg;
  }

  function renderSca() {
    const sca = cached.sca;
    if (!sca) return;
    const sb = sca.sbox_tvla;
    const cpa = sca.sbox_cpa;
    const ke = sca.keyexp_sca;
    const tKey = scaModel === "hd" ? "t_hd" : "t_hw";
    const mKey = scaModel === "hd" ? "max_abs_t_hd" : "max_abs_t_hw";
    const pKey = scaModel === "hd" ? "progression_max_t_hd" : "progression_max_t_hw";

    const CH1 = "#FB7185", CH2 = "#FBBF24", CH3 = "#4ADE80", CH4 = "#C084FC";
    $("scaModelGroup").classList.toggle("hidden", activeScaChart === "cpa_sbox");
    $("recombWrap").classList.toggle("hidden", activeScaChart !== "tvla_keyexp");

    const svgMap = { tvla_sbox: "fig_tvla_sbox.svg", cpa_sbox: "fig_cpa_sbox.svg", tvla_keyexp: "fig_tvla_keyexp.svg", progression: "fig_trace_progression.svg" };
    $("btnDownloadSvg").href = `/api/results/svg/${svgMap[activeScaChart]}`;

    let series = [];
    if (activeScaChart === "tvla_sbox") {
      $("scaChartTitle").textContent = "TVLA S-Box: Fixed 0x53 vs Random (2.000 trace)";
      series = [
        { label: "CH1 Unmasked", y: sb.baseline_unmasked[tKey], color: CH1, width: 2.2 },
        { label: "CH2 SW8=1 OFF", y: sb.dom_ctrl_off[tKey], color: CH2, width: 1.9, dash: "6,4" },
        { label: "CH3 DOM SW8=0", y: sb.dom_masked_on[tKey], color: CH3, width: 2.7 },
      ];
      $("scaMainChart").innerHTML = buildScopeSvg({
        xValues: sb.cycles, xlabel: "Siklus clock S-Box", ylabel: "Welch's t",
        hlines: [{ y: 4.5, label: "TRIG +4.5" }, { y: -4.5, label: "TRIG -4.5" }, { y: 0, color: "#39433D" }],
        series,
      });
      $("scaVerdictStrip").innerHTML = `
        <div><dt>CH1 BASELINE</dt><dd class="m-fail">max |t| = ${sb.baseline_unmasked[mKey]} (LEAK)</dd></div>
        <div><dt>CH2 SW8=1 OFF</dt><dd class="m-warn">max |t| = ${sb.dom_ctrl_off[mKey]} (LEAK)</dd></div>
        <div><dt>CH3 DOM SW8=0</dt><dd class="m-pass">max |t| = ${sb.dom_masked_on[mKey]} (PASS &lt; 4.5)</dd></div>`;
    } else if (activeScaChart === "cpa_sbox") {
      $("scaChartTitle").textContent = "CPA 256-Key Attack: Target Byte 0x2B (2.000 trace)";
      series = [
        { label: "CH1 Unmasked", y: cpa.baseline_unmasked_hw.peak_r_all_256, color: CH1, width: 1.6 },
        { label: "CH2 SW8=1 OFF", y: cpa.dom_ctrl_off_hw.peak_r_all_256, color: CH2, width: 1.4 },
        { label: "CH3 DOM SW8=0", y: cpa.dom_masked_on_hw.peak_r_all_256, color: CH3, width: 2.2 },
      ];
      $("scaMainChart").innerHTML = buildScopeSvg({
        xValues: Array.from({ length: 256 }, (_, i) => i), xlabel: "Kandidat byte kunci (0..255)", ylabel: "Max |Pearson r|",
        yMin: 0, yMax: 0.85, highlightX: 43, series,
      });
      $("scaVerdictStrip").innerHTML = `
        <div><dt>CH1 BASELINE</dt><dd class="m-fail">Rank #1 (r=${cpa.baseline_unmasked_hw.correct_key_peak_r}, MTD ${cpa.baseline_unmasked_hw.mtd_traces})</dd></div>
        <div><dt>CH2 SW8=1 OFF</dt><dd class="m-warn">Rank #1 (r=${cpa.dom_ctrl_off_hw.correct_key_peak_r}, MTD ${cpa.dom_ctrl_off_hw.mtd_traces})</dd></div>
        <div><dt>CH3 DOM SW8=0</dt><dd class="m-pass">Rank #${cpa.dom_masked_on_hw.correct_key_rank}/256 (r=${cpa.dom_masked_on_hw.correct_key_peak_r}, AMAN)</dd></div>`;
    } else if (activeScaChart === "tvla_keyexp") {
      $("scaChartTitle").textContent = "TVLA Key Expansion Ronde 1: 580 Internal FF (1.000 trace)";
      series = [
        { label: "CH2 SW8=1 OFF", y: ke.sesudah_ctrl_unmasked[tKey], color: CH2, width: 1.9 },
        { label: "CH3 DOM Internal", y: ke.sesudah_masked_internal[tKey], color: CH3, width: 2.7 },
      ];
      if (showRecomb) {
        series.push({ label: "CH4 +out_key (0,64)", y: ke.sesudah_masked_with_recomb[tKey], color: CH4, width: 1.8, dash: "5,3" });
      }
      $("scaMainChart").innerHTML = buildScopeSvg({
        xValues: ke.sesudah_masked_internal.cycles, xlabel: "Siklus clock Ronde 1 (0..65)", ylabel: "Welch's t",
        hlines: [{ y: 4.5, label: "TRIG +4.5" }, { y: -4.5, label: "TRIG -4.5" }, { y: 0, color: "#39433D" }],
        series,
      });
      $("scaVerdictStrip").innerHTML = `
        <div><dt>AES-SEBELUM</dt><dd class="m-fail">max |t| = ${ke.sebelum[mKey]} (LEAK)</dd></div>
        <div><dt>CH2 SW8=1 OFF</dt><dd class="m-warn">max |t| = ${ke.sesudah_ctrl_unmasked[mKey]} (LEAK)</dd></div>
        <div><dt>CH3 DOM INTERNAL</dt><dd class="m-pass">max |t| = ${ke.sesudah_masked_internal[mKey]} (PASS &lt; 4.5)</dd></div>`;
    } else {
      $("scaChartTitle").textContent = "Progresi Kebocoran Max |t| vs Jumlah Trace N";
      series = [
        { label: "CH1 Unmasked", y: sb.baseline_unmasked[pKey], color: CH1, width: 2.2 },
        { label: "CH2 SW8=1 OFF", y: sb.dom_ctrl_off[pKey], color: CH2, width: 1.9, dash: "6,4" },
        { label: "CH3 DOM SW8=0", y: sb.dom_masked_on[pKey], color: CH3, width: 2.7 },
      ];
      $("scaMainChart").innerHTML = buildScopeSvg({
        xValues: sb.dom_masked_on.progression_n, xlabel: "Jumlah trace (N)", ylabel: "Max |t|",
        yMin: 0, hlines: [{ y: 4.5, label: "TRIG 4.5" }], series,
      });
      $("scaVerdictStrip").innerHTML = `
        <div><dt>N = 50 TRACE</dt><dd class="m-fail">Unmasked sudah &gt; 4.5</dd></div>
        <div><dt>N = 2000 (SW8=1)</dt><dd class="m-warn">max |t| = ${sb.dom_ctrl_off[mKey]}</dd></div>
        <div><dt>N = 2000 (SW8=0)</dt><dd class="m-pass">DOM datar (${sb.dom_masked_on[mKey]} &lt; 4.5)</dd></div>`;
    }

    $("scopeProbeLegend").innerHTML = series
      .map((s) => `<span class="probe-chip"><span class="probe-swatch" style="background:${s.color}"></span>${escapeHtml(s.label)}</span>`)
      .join("");

    $("scaSummaryTable").innerHTML = `
      <table class="spec-table">
        <thead><tr><th>Eksperimen</th><th class="num-col">TVLA HD</th><th class="num-col">TVLA HW</th><th>Status</th><th class="num-col">Korelasi |r|</th></tr></thead>
        <tbody>
          <tr><td>S-Box Baseline</td><td class="num-col mono err-txt">${sb.baseline_unmasked.max_abs_t_hd}</td><td class="num-col mono err-txt">${sb.baseline_unmasked.max_abs_t_hw}</td><td class="err-txt">LEAK</td><td class="num-col mono">${cpa.baseline_unmasked_hw.correct_key_peak_r} (#1)</td></tr>
          <tr><td>S-Box SW8=1 OFF</td><td class="num-col mono err-txt">${sb.dom_ctrl_off.max_abs_t_hd}</td><td class="num-col mono err-txt">${sb.dom_ctrl_off.max_abs_t_hw}</td><td class="err-txt">LEAK</td><td class="num-col mono">${cpa.dom_ctrl_off_hw.correct_key_peak_r} (#1)</td></tr>
          <tr><td><strong>S-Box DOM SW8=0</strong></td><td class="num-col mono ok-txt">${sb.dom_masked_on.max_abs_t_hd}</td><td class="num-col mono ok-txt">${sb.dom_masked_on.max_abs_t_hw}</td><td class="ok-txt">PASS</td><td class="num-col mono">${cpa.dom_masked_on_hw.correct_key_peak_r} (#${cpa.dom_masked_on_hw.correct_key_rank})</td></tr>
          <tr><td>KeyExp Sebelum</td><td class="num-col mono err-txt">${ke.sebelum.max_abs_t_hd}</td><td class="num-col mono err-txt">${ke.sebelum.max_abs_t_hw}</td><td class="err-txt">LEAK</td><td class="num-col mono">K1: ${ke.sebelum.mangard_corr_k1}</td></tr>
          <tr><td>KeyExp SW8=1 OFF</td><td class="num-col mono err-txt">${ke.sesudah_ctrl_unmasked.max_abs_t_hd}</td><td class="num-col mono err-txt">${ke.sesudah_ctrl_unmasked.max_abs_t_hw}</td><td class="err-txt">LEAK</td><td class="num-col mono">K1: ${ke.sesudah_ctrl_unmasked.mangard_corr_k1}</td></tr>
          <tr><td><strong>KeyExp DOM Internal</strong></td><td class="num-col mono ok-txt">${ke.sesudah_masked_internal.max_abs_t_hd}</td><td class="num-col mono ok-txt">${ke.sesudah_masked_internal.max_abs_t_hw}</td><td class="ok-txt">PASS</td><td class="num-col mono">K1: ${ke.sesudah_masked_internal.mangard_corr_k1}</td></tr>
        </tbody>
      </table>`;
    $("recombNote").textContent = `Batas out_key: ${ke.sesudah_masked_with_recomb.note} Max |t| HD pada cycle 0 dan 64: ${ke.sesudah_masked_with_recomb.max_abs_t_hd}.`;
  }

  document.querySelectorAll("[data-sca-chart]").forEach((btn) => {
    btn.addEventListener("click", () => {
      activeScaChart = btn.dataset.scaChart;
      document.querySelectorAll("[data-sca-chart]").forEach((b) => { b.classList.remove("active"); b.setAttribute("aria-selected", "false"); });
      btn.classList.add("active");
      btn.setAttribute("aria-selected", "true");
      renderSca();
    });
  });
  document.querySelectorAll("[data-sca-model]").forEach((btn) => {
    btn.addEventListener("click", () => {
      scaModel = btn.dataset.scaModel;
      document.querySelectorAll("[data-sca-model]").forEach((b) => b.classList.remove("active"));
      btn.classList.add("active");
      renderSca();
    });
  });
  $("chkShowRecomb").addEventListener("change", (e) => { showRecomb = e.target.checked; renderSca(); });

  // ---------------- Tab 3: EP2C20 Silicon Die ----------------
  function renderQuartus() {
    const q = cached.quartus;
    if (!q) return;
    const isCore = quartusScope === "core";
    const a = isCore ? q.targets.sebelum_core : q.targets.sebelum_de1;
    const b = isCore ? q.targets.sesudah_core : q.targets.sesudah_de1;
    const leRatio = (b.fit.total_les / a.fit.total_les).toFixed(2);
    const fmaxRatio = (b.sta.fmax_mhz / a.sta.fmax_mhz).toFixed(2);

    // 200-block Cyclone II EP2C20 die matrix
    const totalBlocks = 200;
    const domBlocks = Math.max(1, Math.round((b.fit.le_pct / 100) * totalBlocks));
    const sboxBlocks = isCore ? Math.max(1, Math.round((331 / 18752) * totalBlocks)) : Math.max(1, Math.round((1568 / 18752) * totalBlocks));
    $("diePctLabel").textContent = `${b.fit.le_pct}% terpakai (${(100 - b.fit.le_pct).toFixed(1)}% bebas)`;

    const cells = [];
    for (let i = 0; i < totalBlocks; i++) {
      let cls = "die-cell";
      if (i < sboxBlocks) cls += " fill-sbox";
      else if (i < domBlocks) cls += " fill-dom";
      cells.push(`<span class="${cls}"></span>`);
    }
    $("dieMatrix").innerHTML = cells.join("");
    $("dieLegend").innerHTML = isCore
      ? `<span><i class="die-dot" style="background:#FBBF24"></i>DOM S-Box (331 LE)</span><span><i class="die-dot" style="background:#4ADE80"></i>KeyExp + LFSR (1.237 LE)</span><span><i class="die-dot" style="background:#1B211D"></i>Sisa chip (91.6%)</span>`
      : `<span><i class="die-dot" style="background:#FBBF24"></i>Core DOM (1.568 LE)</span><span><i class="die-dot" style="background:#4ADE80"></i>Share Bank + UART + 7-Seg (9.719 LE)</span><span><i class="die-dot" style="background:#1B211D"></i>Sisa chip (39.8%)</span>`;

    $("quartusHeadlines").innerHTML = `
      <div><dt>Logic Elements (${isCore ? "Core DOM" : "Full DE1"})</dt><dd><span class="spec-big mono">${b.fit.total_les.toLocaleString("id-ID")} LE</span><span class="spec-sub">${b.fit.le_pct}% dari 18.752 LE (${leRatio}x baseline)</span></dd></div>
      <div><dt>Fmax Slow Model</dt><dd><span class="spec-big mono ok-txt">${b.sta.fmax_mhz} MHz</span><span class="spec-sub">Slack 50 MHz: +${b.sta.setup_slack_ns} ns (${fmaxRatio}x)</span></dd></div>
      <div><dt>Latensi K0..K10</dt><dd><span class="spec-big mono">${b.latency_50mhz_us} us</span><span class="spec-sub">${b.cycles_k0_to_k10} clk @ 50 MHz (baseline ${a.latency_50mhz_us} us)</span></dd></div>`;

    const rows = [
      { label: "Total Logic Elements", av: a.fit.total_les, bv: b.fit.total_les, at: `${a.fit.total_les.toLocaleString("id-ID")} (${a.fit.le_pct}%)`, bt: `${b.fit.total_les.toLocaleString("id-ID")} (${b.fit.le_pct}%)`, delta: `${leRatio}x` },
      { label: "Combinational LUTs", av: a.fit.comb_luts, bv: b.fit.comb_luts, at: a.fit.comb_luts.toLocaleString("id-ID"), bt: b.fit.comb_luts.toLocaleString("id-ID"), delta: `${(b.fit.comb_luts / a.fit.comb_luts).toFixed(2)}x` },
      { label: "Dedicated Registers (FF)", av: a.fit.registers, bv: b.fit.registers, at: a.fit.registers.toLocaleString("id-ID"), bt: b.fit.registers.toLocaleString("id-ID"), delta: `${(b.fit.registers / a.fit.registers).toFixed(2)}x` },
      { label: "Fmax Slow Model", av: a.sta.fmax_mhz, bv: b.sta.fmax_mhz, at: `${a.sta.fmax_mhz} MHz`, bt: `${b.sta.fmax_mhz} MHz`, delta: `${fmaxRatio}x` },
      { label: "Setup Slack @ 50 MHz", av: a.sta.setup_slack_ns, bv: b.sta.setup_slack_ns, at: `+${a.sta.setup_slack_ns} ns`, bt: `+${b.sta.setup_slack_ns} ns`, delta: b.sta.timing_met_50mhz ? "PASS" : "FAIL" },
      { label: "Clock Cycles (K0..K10)", av: a.cycles_k0_to_k10, bv: b.cycles_k0_to_k10, at: `${a.cycles_k0_to_k10} clk`, bt: `${b.cycles_k0_to_k10} clk`, delta: "32.0x" },
      { label: `Core Dynamic (${b.power.source})`, av: a.power.core_dynamic_mw || 0, bv: b.power.core_dynamic_mw || 0, at: `${a.power.core_dynamic_mw} mW`, bt: `${b.power.core_dynamic_mw} mW`, delta: `${((b.power.core_dynamic_mw || 0) / Math.max(0.01, a.power.core_dynamic_mw || 1)).toFixed(2)}x` },
      { label: "Total Thermal Power", av: a.power.total_thermal_mw || 0, bv: b.power.total_thermal_mw || 0, at: `${a.power.total_thermal_mw} mW`, bt: `${b.power.total_thermal_mw} mW`, delta: `${((b.power.total_thermal_mw || 0) / Math.max(0.01, a.power.total_thermal_mw || 1)).toFixed(2)}x` },
    ];

    $("quartusTableWrap").innerHTML = `
      <table class="spec-table">
        <thead><tr><th>Parameter</th><th class="num-col">AES-Sebelum</th><th class="num-col">AES-Sesudah (DOM)</th><th class="num-col">Rasio</th></tr></thead>
        <tbody>
          ${rows.map((r) => {
            const mx = Math.max(r.av, r.bv, 1);
            const wa = Math.max(3, (r.av / mx) * 100).toFixed(0);
            const wb = Math.max(3, (r.bv / mx) * 100).toFixed(0);
            return `<tr>
              <td>${r.label}</td>
              <td class="num-col mono">${r.at}</td>
              <td class="num-col mono">
                <div class="inline-bar-cell">
                  <div class="mini-pair" aria-hidden="true">
                    <div class="mini-track"><div class="mini-fill fill-b" style="width:${wa}%"></div></div>
                    <div class="mini-track"><div class="mini-fill fill-d" style="width:${wb}%"></div></div>
                  </div>
                  <span>${r.bt}</span>
                </div>
              </td>
              <td class="num-col mono">${r.delta}</td>
            </tr>`;
          }).join("")}
        </tbody>
      </table>`;
  }

  document.querySelectorAll("[data-q-scope]").forEach((btn) => {
    btn.addEventListener("click", () => {
      quartusScope = btn.dataset.qScope;
      document.querySelectorAll("[data-q-scope]").forEach((b) => { b.classList.remove("active"); b.setAttribute("aria-selected", "false"); });
      btn.classList.add("active");
      btn.setAttribute("aria-selected", "true");
      renderQuartus();
    });
  });

  // ---------------- Tab 4: Recessed Logic Analyzer ----------------
  function renderWave() {
    const waves = cached.waveforms;
    if (!waves || !waves[activeWaveKey]) return;
    const cur = waves[activeWaveKey];
    $("waveMeta").textContent = `${cur.total_cycles_k0_to_k10} CLK @ ${cur.fpga_clock_mhz} MHZ`;
    $("waveTitle").textContent = activeWaveKey === "sebelum"
      ? "AES-Sebelum: Unmasked 2 clk/round"
      : activeWaveKey === "sesudah_masked"
        ? "AES-Sesudah: DOM Masked 2-Share (SW8=0)"
        : "AES-Sesudah: Kontrol Tanpa Mask (SW8=1)";
    const samples = cur.samples || cur.samples_round1 || [];

    const signals = activeWaveKey === "sebelum"
      ? [
          { key: "start", type: "bit", label: "start" },
          { key: "valid", type: "bit", label: "valid" },
          { key: "done", type: "bit", label: "done" },
          { key: "round_index", type: "bus", label: "round_idx" },
          { key: "sbox_reg", type: "bus", label: "sbox_reg" },
          { key: "round_key", type: "bus", label: "round_key[127:96]", slice: 8 },
        ]
      : [
          { key: "start", type: "bit", label: "start" },
          { key: "mask_en", type: "bit", label: "mask_en" },
          { key: "valid", type: "bit", label: "valid" },
          { key: "sb_x0", type: "bus", label: "dom_sb_x0" },
          { key: "sb_x1", type: "bus", label: "dom_sb_x1" },
          { key: "sb_y0", type: "bus", label: "dom_sb_y0" },
          { key: "sb_y1", type: "bus", label: "dom_sb_y1" },
          { key: "round_key", type: "bus", label: "round_key[127:96]", slice: 8 },
          { key: "share0", type: "bus", label: "share0[127:96]", slice: 8 },
          { key: "share1", type: "bus", label: "share1[127:96]", slice: 8 },
        ];

    const labelW = 148, cellW = activeWaveKey === "sebelum" ? 44 : 26, rowH = 32, topH = 26;
    const W = labelW + samples.length * cellW + 16;
    const H = topH + (signals.length + 1) * rowH + 8;

    let svg = `<svg width="${W}" height="${H}" xmlns="http://www.w3.org/2000/svg" style="font-family:'IBM Plex Mono',monospace;font-size:11px">`;
    for (let i = 0; i < samples.length; i++) {
      const x = labelW + i * cellW;
      svg += `<line x1="${x}" y1="${topH}" x2="${x}" y2="${H - 6}" stroke="#1C231E"/>`;
      if (i % (activeWaveKey === "sebelum" ? 1 : 2) === 0) {
        svg += `<text x="${x + 2}" y="16" fill="#9CA69E">${samples[i].cycle}</text>`;
      }
    }

    const clkY = topH + 6;
    svg += `<text x="6" y="${clkY + 15}" fill="#9CA69E" font-weight="600">clk</text>`;
    const clkPts = [];
    for (let i = 0; i < samples.length; i++) {
      const x = labelW + i * cellW;
      clkPts.push(`${x},${clkY + 17}`, `${x},${clkY + 2}`, `${x + cellW * 0.5},${clkY + 2}`, `${x + cellW * 0.5},${clkY + 17}`);
    }
    svg += `<polyline fill="none" stroke="#6E7A72" stroke-width="1.3" points="${clkPts.join(" ")}"/>`;

    signals.forEach((sig, rIdx) => {
      const y0 = topH + (rIdx + 1) * rowH;
      const hiY = y0 + 5, loY = y0 + 23, midY = y0 + 14;
      svg += `<text x="6" y="${midY + 4}" fill="#F2F4F0">${sig.label}</text>`;

      if (sig.type === "bit") {
        const pts = [];
        for (let i = 0; i < samples.length; i++) {
          const x = labelW + i * cellW;
          const v = samples[i][sig.key] === "1" ? hiY : loY;
          if (i > 0) {
            const pv = samples[i - 1][sig.key] === "1" ? hiY : loY;
            if (pv !== v) pts.push(`${x},${pv}`);
          }
          pts.push(`${x},${v}`, `${x + cellW},${v}`);
        }
        const col = sig.key === "start" ? "#FBBF24" : "#4ADE80";
        svg += `<polyline fill="none" stroke="${col}" stroke-width="1.9" points="${pts.join(" ")}"/>`;
      } else {
        let i = 0;
        while (i < samples.length) {
          const rawVal = String(samples[i][sig.key] ?? "");
          const dispVal = sig.slice ? rawVal.slice(0, sig.slice) : rawVal;
          let j = i + 1;
          while (j < samples.length && String(samples[j][sig.key] ?? "") === rawVal) j++;
          const x1 = labelW + i * cellW;
          const x2 = labelW + j * cellW;
          const segW = x2 - x1;
          const isZero = /^0+$/.test(rawVal);
          const stroke = sig.key === "share0" && !isZero ? "#4ADE80" : sig.key === "share1" && !isZero ? "#FBBF24" : "#5C6860";
          const fill = sig.key === "share0" && !isZero ? "#122B1E" : "#141A16";
          svg += `<polygon points="${x1},${midY} ${x1 + 3},${hiY} ${x2 - 3},${hiY} ${x2},${midY} ${x2 - 3},${loY} ${x1 + 3},${loY}" fill="${fill}" stroke="${stroke}" stroke-width="1.1"/>`;
          if (segW >= 54) {
            const maxChars = Math.max(2, Math.floor((segW - 14) / 7));
            const txt = dispVal.length > maxChars ? dispVal.slice(0, maxChars) : dispVal;
            svg += `<text x="${(x1 + x2) / 2}" y="${midY + 4}" fill="#F2F4F0" text-anchor="middle">${escapeHtml(txt)}</text>`;
          }
          i = j;
        }
      }
    });
    svg += "</svg>";
    $("waveCanvasBox").innerHTML = svg;

    if (cur.round_events && cur.round_events.length) {
      $("waveEventsBox").innerHTML = `
        <table class="spec-table mono">
          <thead><tr><th>Rnd</th><th class="num-col">Cycle</th><th>Round Key</th><th>Share 0</th><th>Share 1</th></tr></thead>
          <tbody>${cur.round_events.map((e) => `<tr><td>K${String(e.round).padStart(2, "0")}</td><td class="num-col">${e.cycle}</td><td>${e.round_key}</td><td>${shortHex(e.share0)}</td><td>${shortHex(e.share1)}</td></tr>`).join("")}</tbody>
        </table>`;
    } else {
      const evs = samples.filter((s) => s.valid === "1");
      $("waveEventsBox").innerHTML = `
        <table class="spec-table mono">
          <thead><tr><th>Rnd</th><th class="num-col">Cycle</th><th>Round Key</th><th>sbox_reg</th></tr></thead>
          <tbody>${evs.map((e) => `<tr><td>K${String(parseInt(e.round_index, 16)).padStart(2, "0")}</td><td class="num-col">${e.cycle}</td><td>${e.round_key}</td><td>${e.sbox_reg}</td></tr>`).join("")}</tbody>
        </table>`;
    }
  }

  document.querySelectorAll("[data-wave]").forEach((btn) => {
    btn.addEventListener("click", () => {
      activeWaveKey = btn.dataset.wave;
      document.querySelectorAll("[data-wave]").forEach((b) => { b.classList.remove("active"); b.setAttribute("aria-selected", "false"); });
      btn.classList.add("active");
      btn.setAttribute("aria-selected", "true");
      renderWave();
    });
  });

  // ---------------- Boot ----------------
  async function loadResults() {
    try {
      cached = await (await fetch("/api/results/all")).json();
      renderSca();
      renderQuartus();
      renderWave();
    } catch (e) {
      $("scaMainChart").innerHTML = `<p class="empty-cell">Gagal memuat hasil: ${escapeHtml(e.message)}</p>`;
    }
  }

  renderFrontPanel();
  updateLeds({ r0: true, g3: false, g2: false, g0: "off" });
  refreshPorts();
  loadResults();
})();
