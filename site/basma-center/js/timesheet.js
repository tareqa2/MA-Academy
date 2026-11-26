// منطق مشترك بين timesheet.html (مرشد) و admin.html (إدارة) — مركز بسمه
(function () {
  const API_BASE = window.BASMA_API_CONFIG.baseUrl;

  function authHeaders() {
    const token = sessionStorage.getItem("basma_id_token");
    return { Authorization: "Bearer " + token };
  }

  async function errorFrom(res, fallback) {
    const err = await res.json().catch(() => ({}));
    if (res.status === 401) return new Error("انتهت الجلسة — يرجى تسجيل الدخول من جديد.");
    return new Error(err.error || fallback);
  }

  // query: "YYYY-MM" (شهر) أو { from: "YYYY-MM-DD", to: "YYYY-MM-DD" } (فترة)
  async function fetchEntries(query) {
    const params = typeof query === "string" ? { month: query } : (query || {});
    const qs = new URLSearchParams(Object.entries(params).filter(([, v]) => v)).toString();
    const url = `${API_BASE}/entries?${qs}`;
    const res = await fetch(url, { headers: authHeaders() });
    if (!res.ok) throw await errorFrom(res, "تعذّر تحميل التسجيلات");
    return res.json();
  }

  async function createEntry(entry) {
    const res = await fetch(`${API_BASE}/entries`, {
      method: "POST",
      headers: { ...authHeaders(), "Content-Type": "application/json" },
      body: JSON.stringify(entry),
    });
    if (!res.ok) throw await errorFrom(res, "تعذّر حفظ التسجيل");
    return res.json();
  }

  // ---------- أدوات الإدارة (admins فقط — السيرفر يتحقق أيضًا) ----------
  async function adminCall(method, path, body, fallback) {
    const opts = { method, headers: authHeaders() };
    if (body) { opts.headers["Content-Type"] = "application/json"; opts.body = JSON.stringify(body); }
    let res;
    try {
      res = await fetch(`${API_BASE}${path}`, opts);
    } catch (e) {
      // لا رد من السيرفر (المسار غير موجود بعد / CORS / الطلب كبير / لا إنترنت) — المتصفح يخفي السبب
      throw new Error(`${fallback} — لا يوجد رد من السيرفر. تأكدوا من الاتصال، وأن إعداد السيرفر محدَّث (setup-basma-timesheet.sh).`);
    }
    if (!res.ok) throw await errorFrom(res, fallback);
    return res.json();
  }
  // كل أسماء المدارس المحفوظة في التسجيلات (لإكمال قائمة الاختيار)
  async function fetchSchools() {
    const res = await fetch(`${API_BASE}/schools`, { headers: authHeaders() });
    if (!res.ok) return [];
    return res.json();
  }
  const adminListUsers = () => adminCall("GET", "/admin/users", null, "تعذّر تحميل المستخدمين");
  const adminDeleteUser = (username, deleteEntries) =>
    adminCall("DELETE", `/admin/users?username=${encodeURIComponent(username)}${deleteEntries ? "&deleteEntries=1" : ""}`, null, "تعذّر حذف المستخدم");
  const adminCreateEntry = (entry) => adminCall("POST", "/admin/entries", entry, "تعذّر حفظ التسجيل");
  const adminUpdateEntry = (id, entry) => adminCall("PUT", `/admin/entries/${encodeURIComponent(id)}`, entry, "تعذّر حفظ التعديل");
  const adminDeleteEntry = (id) => adminCall("DELETE", `/admin/entries/${encodeURIComponent(id)}`, null, "تعذّر حذف التسجيل");

  // ---------- نظام الحصص: الحصة = 45 دقيقة ----------
  const PERIOD_MIN = 45;
  const MAX_PERIOD = 10;
  const ORD = ["", "الأولى", "الثانية", "الثالثة", "الرابعة", "الخامسة", "السادسة", "السابعة", "الثامنة", "التاسعة", "العاشرة"];
  const periodName = (n) => "الحصة " + (ORD[n] || n);

  // يملأ <select> بالحصص: الحصة الأولى ← العاشرة (القيمة = رقم الحصة)
  function fillPeriodSelect(sel, placeholder) {
    let html = `<option value="">${placeholder || "اختاروا"}</option>`;
    for (let n = 1; n <= MAX_PERIOD; n++) html += `<option value="${n}">${periodName(n)}</option>`;
    sel.innerHTML = html;
  }

  // من الحصة الأولى حتى الثانية = 2 حصص (الحصتان محسوبتان). 0 إذا غير صالح
  function periodsBetween(from, to) {
    const a = Number(from), b = Number(to);
    if (!a || !b || b < a) return 0;
    return b - a + 1;
  }
  const periodsToHours = (p) => (p * PERIOD_MIN) / 60;

  // عدد حصص التسجيل. تسجيلات قديمة بالساعات تُحوَّل: الدقائق ÷ 45
  function entryPeriods(e) {
    if (e.periods !== undefined && e.periods !== null && e.periods !== "") return Number(e.periods);
    return (Number(e.hours || 0) * 60) / PERIOD_MIN;
  }
  const totalPeriods = (entries) => entries.reduce((s, e) => s + entryPeriods(e), 0);

  // رقم بدون أصفار زائدة: 3 ، 1.5 ، 0.75
  const num = (n) => String(Math.round(Number(n || 0) * 100) / 100);
  function periodsText(n) {
    n = Math.round(Number(n || 0) * 100) / 100;
    if (n === 1) return "حصة واحدة";
    if (n === 2) return "حصتان";
    if (Number.isInteger(n) && n >= 3 && n <= 10) return `${n} حصص`;
    return `${num(n)} حصة`;
  }
  const hoursText = (h) => `${num(h)} ساعة`;
  // المجمل: حصص + ساعات
  const durationText = (periods, hours) => `${periodsText(periods)} · ${hoursText(hours)}`;
  const totalText = (entries) => durationText(totalPeriods(entries), totalHours(entries));

  // وصف المدة في الجداول: "الأولى – الثانية" أو "الحصة الثالثة"، أو أوقات التسجيلات القديمة
  function spanLabel(e) {
    const a = Number(e.period_from), b = Number(e.period_to);
    if (a && b) return a === b ? periodName(a) : `${ORD[a] || a} – ${ORD[b] || b}`;
    return e.start_time ? `\u2066${e.start_time}–${e.end_time}\u2069` : "—"; // عزل LTR: 08:00–09:30
  }
  const spanFrom = (e) => (Number(e.period_from) ? periodName(Number(e.period_from)) : e.start_time || "");
  const spanTo = (e) => (Number(e.period_to) ? periodName(Number(e.period_to)) : e.end_time || "");

  // (النظام القديم) يملأ <select> بأوقات بفارق نصف ساعة (06:00 ← 23:30)
  function fillTimeSelect(sel, placeholder) {
    let html = `<option value="">${placeholder || "اختاروا"}</option>`;
    for (let m = 6 * 60; m < 24 * 60; m += 30) {
      const t = `${String(Math.floor(m / 60)).padStart(2, "0")}:${m % 60 ? "30" : "00"}`;
      html += `<option value="${t}">${t}</option>`;
    }
    sel.innerHTML = html;
  }

  // يرفع ملفًا (إن وُجد) ويعيد مفتاحه في S3، أو null
  async function uploadIfAny(file) {
    if (!file) return null;
    if (file.size > 10 * 1024 * 1024) throw new Error(`الملف "${file.name}" أكبر من 10MB`);
    const res = await fetch(`${API_BASE}/upload-url`, {
      method: "POST",
      headers: { ...authHeaders(), "Content-Type": "application/json" },
      body: JSON.stringify({ filename: file.name }),
    });
    if (!res.ok) throw await errorFrom(res, "تعذّر تجهيز رفع الملف");
    const { uploadUrl, fileKey } = await res.json();
    const put = await fetch(uploadUrl, { method: "PUT", body: file });
    if (!put.ok) throw new Error(`تعذّر رفع الملف "${file.name}"`);
    return fileKey;
  }

  // رفع ملف إلى قسم "الملفات" العام — بدون تسجيل ساعات وبدون تحديد نوع
  async function uploadStandalone(file) {
    if (file.size > 100 * 1024 * 1024) throw new Error(`الملف "${file.name}" أكبر من 100MB`);
    const res = await fetch(`${API_BASE}/files/upload-url`, {
      method: "POST",
      headers: { ...authHeaders(), "Content-Type": "application/json" },
      body: JSON.stringify({ filename: file.name }),
    });
    if (!res.ok) throw await errorFrom(res, "تعذّر تجهيز رفع الملف");
    const { uploadUrl } = await res.json();
    const put = await fetch(uploadUrl, { method: "PUT", body: file });
    if (!put.ok) throw new Error(`تعذّر رفع الملف "${file.name}"`);
  }

  // type: invoice | hours_report | file (مرفق التسجيلات القديمة)
  async function requestDownloadUrl(entryId, type) {
    const q = type ? `?type=${encodeURIComponent(type)}` : "";
    const res = await fetch(`${API_BASE}/entries/${entryId}/download-url${q}`, { headers: authHeaders() });
    if (!res.ok) throw await errorFrom(res, "تعذّر تجهيز رابط التنزيل");
    return res.json(); // { downloadUrl }
  }

  function totalHours(entries) {
    return entries.reduce((sum, e) => sum + Number(e.hours || 0), 0);
  }

  function groupByCounselor(entries) {
    const map = {};
    entries.forEach((e) => {
      if (!map[e.email]) map[e.email] = [];
      map[e.email].push(e);
    });
    return map;
  }

  function hoursBetween(start, end) {
    if (!/^\d{2}:\d{2}$/.test(start || "") || !/^\d{2}:\d{2}$/.test(end || "")) return 0;
    const m = (t) => Number(t.slice(0, 2)) * 60 + Number(t.slice(3));
    return Math.max(0, (m(end) - m(start)) / 60);
  }

  function exportCsv(entries, opts) {
    opts = opts || {};
    const showEmail = !!opts.showEmail;
    const head = ["التاريخ", "من الحصة", "حتى الحصة", "عدد الحصص", "الساعات", "المدرسة", "الصف/الطالب/المجموعة", "التقرير"];
    const headerRow = showEmail ? ["المرشد", "البريد", ...head] : head;
    const rows = sorted(entries).map((e) => {
      const base = [e.date, spanFrom(e), spanTo(e), num(entryPeriods(e)), num(e.hours), e.school, e.group || "", e.report || ""];
      return (showEmail ? [e.name || "", e.email, ...base] : base).map(csvEscape).join(",");
    });
    const pad = showEmail ? ["", ""] : [];
    const totalRow = [...pad, "المجموع", "", "", num(totalPeriods(entries)), num(totalHours(entries)), "", "", ""].map(csvEscape).join(",");
    const csv = "﻿" + [headerRow.join(","), ...rows, totalRow].join("\r\n");
    download(new Blob([csv], { type: "text/csv;charset=utf-8;" }), `basma-hours-${opts.month || "report"}.csv`);
  }

  // ================= التقارير: طباعة / PDF / Word / بريد =================
  // opts: { title, period, groupBy: "counselor" | "school" | "none", includeReports, showCounselor }

  // يجمع بيانات التقرير مرة واحدة — كل الصيغ (طباعة، PDF، Word) تُبنى من نفس الشيء
  function reportModel(entries, opts) {
    opts = opts || {};
    const list = sorted(entries);
    const who = (e) => e.name || e.email || "";
    const groups = {};
    list.forEach((e) => {
      const k = opts.groupBy === "school" ? (e.school || "—") : opts.groupBy === "counselor" ? who(e) : "";
      (groups[k] = groups[k] || []).push(e);
    });
    const showWho = !!opts.showCounselor && opts.groupBy !== "counselor";
    const showSchool = opts.groupBy !== "school";
    const cols = ["التاريخ", "من الحصة", "حتى الحصة", "الحصص", "الساعات"]
      .concat(showWho ? ["المرشد/ة"] : [])
      .concat(showSchool ? ["المدرسة"] : [])
      .concat(["الصف/الطالب/المجموعة"]);
    const sections = Object.keys(groups).sort((a, b) => a.localeCompare(b, "ar")).map((k) => {
      const rows = groups[k];
      return {
        heading: k ? (opts.groupBy === "school" ? "المدرسة: " : "") + k : "",
        rows: rows.map((e) => ({
          cells: [e.date, spanFrom(e) || "—", spanTo(e) || "—", num(entryPeriods(e)), num(e.hours)]
            .concat(showWho ? [who(e)] : [])
            .concat(showSchool ? [e.school || ""] : [])
            .concat([e.group || "—"]),
          report: opts.includeReports && e.report ? e.report : "",
        })),
        totalPeriods: num(totalPeriods(rows)),
        totalHours: num(totalHours(rows)),
        note: `${rows.length} أيام عمل` + (opts.groupBy === "school" ? ` · ${new Set(rows.map(who)).size} مرشدين` : ""),
      };
    });
    return {
      title: (opts.title || "تقرير ساعات عمل") + " — مركز بسمه",
      period: opts.period || "",
      issued: new Date().toLocaleDateString("en-GB"),
      cols, sections, empty: !list.length,
      grand: list.length && sections.length > 1 ? `المجموع الكلي: ${totalText(list)} · ${list.length} أيام عمل` : "",
      summary: `${totalText(list)} · ${list.length} أيام عمل`,
      signLeft: opts.showCounselor ? "" : "توقيع المرشد/ة: ____________",
    };
  }

  const escHtml = (s) => String(s ?? "").replace(/[&<>"]/g, (c) => ({ "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;" }[c]));

  // CSS محصور داخل .rep-doc حتى لا يتأثر بالصفحة عند توليد PDF داخلها
  const REPORT_CSS = `
    .rep-doc{font-family:'Cairo',Arial,sans-serif;color:#1c2e2b;direction:rtl;background:#fff}
    .rep-doc header{display:flex;justify-content:space-between;align-items:flex-end;border-bottom:3px solid #2A8FC7;padding-bottom:12px;margin-bottom:22px;gap:16px}
    .rep-doc h1{font-size:20px;margin:0} .rep-doc header p{margin:0;color:#5c6b68;font-size:13px}
    .rep-doc h2{font-size:15px;margin:22px 0 8px}
    .rep-doc table{width:100%;border-collapse:collapse;font-size:12.5px;page-break-inside:auto}
    .rep-doc tr{page-break-inside:avoid;break-inside:avoid}
    .rep-doc th,.rep-doc td{border:1px solid #d5e3ec;padding:6px 8px;text-align:right;vertical-align:top}
    .rep-doc th{background:#eef6fb} .rep-doc tfoot td{font-weight:800;background:#f7f9fa}
    .rep-doc tr.rep td{background:#fcfcfd;color:#3b4a47;font-size:12px;white-space:pre-wrap;line-height:1.7}
    .rep-doc .grand{margin-top:22px;font-weight:800;font-size:15px}
    .rep-doc .sign{margin-top:48px;display:flex;justify-content:space-between;font-size:13px;color:#5c6b68}`;

  function reportBodyHtml(m) {
    const n = m.cols.length;
    const sections = m.sections.map((s) => `
      <section>
        ${s.heading ? `<h2>${escHtml(s.heading)}</h2>` : ""}
        <table>
          <thead><tr>${m.cols.map((c) => `<th>${c}</th>`).join("")}</tr></thead>
          <tbody>${s.rows.map((r) => `<tr>${r.cells.map((c) => `<td>${escHtml(c)}</td>`).join("")}</tr>` +
            (r.report ? `<tr class="rep"><td colspan="${n}"><b>التقرير:</b> ${escHtml(r.report)}</td></tr>` : "")).join("")}</tbody>
          <tfoot><tr><td colspan="3">المجموع</td><td>${s.totalPeriods}</td><td>${s.totalHours}</td>
            <td colspan="${n - 5}">${escHtml(s.note)}</td></tr></tfoot>
        </table>
      </section>`).join("");
    return `<div class="rep-doc">
      <header><div><h1>${escHtml(m.title)}</h1><p>${escHtml(m.period)}</p></div>
      <p>تاريخ الإصدار: ${m.issued}</p></header>
      ${m.empty ? "<p>لا توجد تسجيلات مطابقة.</p>" : sections}
      ${m.grand ? `<p class="grand">${escHtml(m.grand)}</p>` : ""}
      <div class="sign"><span>${m.signLeft}</span><span>توقيع الإدارة: ____________</span></div>
    </div>`;
  }

  // شعار مركز بسمه كخلفية باهتة في كل صفحة (صورة شفافة جاهزة بنسبة 10%)
  const WATERMARK_URL = () => new URL("img/basma-watermark.png", document.baseURI).href;
  let wmImg = null;
  function loadWatermark() {
    wmImg = wmImg || new Promise((ok) => {
      const im = new Image();
      im.onload = () => ok(im);
      im.onerror = () => { wmImg = null; ok(null); }; // بدون شعار أفضل من فشل التقرير
      im.src = WATERMARK_URL();
    });
    return wmImg;
  }
  // يرسم الشعار في وسط مساحة (w × h) بعرض 70% منها
  function drawWatermark(ctx, im, w, h) {
    if (!im) return;
    const ww = w * 0.7, wh = ww * (im.naturalHeight / im.naturalWidth);
    ctx.drawImage(im, (w - ww) / 2, (h - wh) / 2, ww, wh);
  }

  // نافذة طباعة (المتصفح يعرض أيضًا "حفظ كـ PDF")
  function printReport(entries, opts) {
    const m = reportModel(entries, opts);
    const html = `<!DOCTYPE html><html lang="ar" dir="rtl"><head><meta charset="UTF-8">
      <title>${escHtml(m.title)}</title>
      <link href="https://fonts.googleapis.com/css2?family=Cairo:wght@400;700;800&display=swap" rel="stylesheet">
      <style>body{margin:32px}${REPORT_CSS}
        .wm{position:fixed;top:50%;left:50%;width:70%;transform:translate(-50%,-50%);z-index:-1;pointer-events:none}
        @media print{body{margin:12mm}}</style></head><body>
      <img class="wm" src="${WATERMARK_URL()}" alt="">
      ${reportBodyHtml(m)}
      <script>window.onload=function(){setTimeout(function(){window.print()},400)}<\/script>
      </body></html>`;
    const w = window.open("", "_blank");
    if (!w) { alert("يرجى السماح بالنوافذ المنبثقة لهذا الموقع لعرض التقرير."); return; }
    w.document.open(); w.document.write(html); w.document.close();
  }

  // تحميل مكتبة من CDN عند الحاجة فقط (لا تُبطئ فتح الصفحة)
  const loaded = {};
  function loadScript(src, globalName) {
    if (window[globalName]) return Promise.resolve(window[globalName]);
    loaded[src] = loaded[src] || new Promise((ok, fail) => {
      const s = document.createElement("script");
      s.src = src;
      s.onload = () => (window[globalName] ? ok(window[globalName]) : fail(new Error("تعذّر تحميل المكتبة")));
      s.onerror = () => { delete loaded[src]; fail(new Error("تعذّر تحميل مكتبة التقارير — تأكدوا من الاتصال بالإنترنت.")); };
      document.head.appendChild(s);
    });
    return loaded[src];
  }
  const H2C_SRC = "https://cdn.jsdelivr.net/npm/html2canvas@1.4.1/dist/html2canvas.min.js";
  const JSPDF_SRC = "https://cdn.jsdelivr.net/npm/jspdf@2.5.2/dist/jspdf.umd.min.js";
  const DOCX_SRC = "https://cdn.jsdelivr.net/npm/docx@8.5.0/build/index.umd.js";

  // ملف PDF حقيقي (Blob): المتصفح نفسه يرسم التقرير (foreignObject) فيبقى العربي متصلًا ومسافاته صحيحة،
  // ثم نقسّمه لصفحات A4 — القطع يكون بين الأسطر وليس في وسط سطر
  async function reportPdfBlob(entries, opts) {
    const h2c = await loadScript(H2C_SRC, "html2canvas");
    const { jsPDF } = await loadScript(JSPDF_SRC, "jspdf");
    const m = reportModel(entries, opts);
    const wm = await loadWatermark();
    // إطار مخفي: التقرير يكون عند (0,0) داخل مستنده الخاص — شرط لعمل الرسم الأصلي للمتصفح
    const host = document.createElement("iframe");
    host.setAttribute("aria-hidden", "true");
    host.style.cssText = "position:fixed;top:0;left:-12000px;width:780px;height:1200px;border:0;visibility:hidden";
    document.body.appendChild(host);
    try {
      const d = host.contentDocument;
      d.open();
      d.write(`<!DOCTYPE html><html lang="ar" dir="rtl"><head><meta charset="UTF-8">
        <link href="https://fonts.googleapis.com/css2?family=Cairo:wght@400;700;800&display=swap" rel="stylesheet">
        <style>html,body{margin:0;background:#fff}${REPORT_CSS} .rep-doc{width:760px;padding:10px} .rep-doc .sign{margin-top:36px}</style>
        </head><body>${reportBodyHtml(m)}</body></html>`);
      d.close();
      await new Promise((r) => (d.readyState === "complete" ? r() : host.addEventListener("load", r, { once: true })));
      if (d.fonts && d.fonts.ready) await Promise.race([d.fonts.ready, new Promise((r) => setTimeout(r, 2500))]);
      const el = d.querySelector(".rep-doc");
      host.style.height = el.scrollHeight + 40 + "px";
      const scale = 2;
      const canvas = await h2c(el, { scale, backgroundColor: "#ffffff", foreignObjectRendering: true, logging: false,
        windowWidth: 780, windowHeight: el.scrollHeight + 40, scrollX: 0, scrollY: 0 });
      // نقاط القطع المسموحة: بداية كل سطر جدول / عنوان / مجموع
      const top0 = el.getBoundingClientRect().top;
      const cuts = [...el.querySelectorAll("tr, h2, .grand, .sign")]
        .map((x) => Math.round((x.getBoundingClientRect().top - top0) * scale)).filter((y) => y > 0).sort((a, b) => a - b);

      const pdf = new jsPDF({ unit: "mm", format: "a4", orientation: "portrait" });
      const margin = 10, usableW = 210 - margin * 2, usableH = 297 - margin * 2 - 6;
      const pxPerMm = canvas.width / usableW;
      const pageH = Math.floor(usableH * pxPerMm);
      const slices = [];
      for (let start = 0; start < canvas.height;) {
        let end = start + pageH;
        if (end >= canvas.height) end = canvas.height;
        else {
          const c = cuts.filter((y) => y > start + pageH * 0.3 && y <= end).pop();
          if (c) end = c;
        }
        slices.push([start, end]);
        start = end;
      }
      slices.forEach(([s0, s1], i) => {
        const part = document.createElement("canvas");
        part.width = canvas.width; part.height = s1 - s0;
        const ctx = part.getContext("2d");
        // الشعار في وسط الصفحة الكاملة (وليس فقط وسط الجزء المكتوب)
        part.height = Math.max(s1 - s0, pageH);
        ctx.fillStyle = "#fff"; ctx.fillRect(0, 0, part.width, part.height);
        drawWatermark(ctx, wm, part.width, pageH);
        ctx.globalCompositeOperation = "multiply";
        ctx.drawImage(canvas, 0, s0, canvas.width, s1 - s0, 0, 0, canvas.width, s1 - s0);
        ctx.globalCompositeOperation = "source-over";
        if (i) pdf.addPage();
        pdf.addImage(part.toDataURL("image/jpeg", 0.9), "JPEG", margin, margin, usableW, part.height / pxPerMm);
        if (slices.length > 1) {
          pdf.setFontSize(9); pdf.setTextColor(120);
          pdf.text(`${i + 1} / ${slices.length}`, 105, 290, { align: "center" });
        }
      });
      return pdf.output("blob");
    } finally {
      host.remove();
    }
  }

  // ملف Word ‎(.docx) حقيقي — اتجاه من اليمين لليسار في الفقرات والجداول
  async function reportDocxBlob(entries, opts) {
    const D = await loadScript(DOCX_SRC, "docx");
    const m = reportModel(entries, opts);
    const FONT = "Arial";
    const run = (text, o) => new D.TextRun({ text: String(text ?? ""), rightToLeft: true, font: FONT, size: 20, ...(o || {}) });
    const para = (text, o, runOpts) => new D.Paragraph({
      bidirectional: true, spacing: { after: 80 },
      children: [run(text, runOpts)], ...(o || {}),
    });
    const n = m.cols.length;
    const W = 9638; // عرض الصفحة المتاح (A4 مع هوامش 2 سم) بوحدة DXA
    // عرض الأعمدة: الأعمدة الرقمية ضيقة، والنصية أعرض
    const weights = m.cols.map((c) => (["الحصص", "الساعات"].includes(c) ? 0.7 : c === "التاريخ" ? 1.1 : c.startsWith("من") || c.startsWith("حتى") ? 1.2 : 1.6));
    const sum = weights.reduce((a, b) => a + b, 0);
    const widths = weights.map((w) => Math.round((w / sum) * W));
    const border = { style: D.BorderStyle.SINGLE, size: 4, color: "D5E3EC" };
    const borders = { top: border, bottom: border, left: border, right: border };
    const cell = (text, i, o) => new D.TableCell({
      width: { size: o && o.span ? widths.slice(i, i + o.span).reduce((a, b) => a + b, 0) : widths[i], type: D.WidthType.DXA },
      columnSpan: o && o.span, borders, shading: o && o.fill ? { fill: o.fill, type: D.ShadingType.CLEAR, color: "auto" } : undefined,
      margins: { top: 60, bottom: 60, left: 90, right: 90 },
      children: [para(text, { spacing: { after: 0 } }, { bold: !!(o && o.bold), size: o && o.size ? o.size : 19, color: o && o.color })],
    });
    const children = [
      para(m.title, { spacing: { after: 60 } }, { bold: true, size: 32, color: "1C2E2B" }),
      para(m.period, { spacing: { after: 40 } }, { color: "5C6B68" }),
      para(`تاريخ الإصدار: ${m.issued}`, {
        spacing: { after: 240 },
        border: { bottom: { style: D.BorderStyle.SINGLE, size: 18, color: "2A8FC7", space: 6 } },
      }, { color: "5C6B68", size: 18 }),
    ];
    if (m.empty) children.push(para("لا توجد تسجيلات مطابقة."));
    m.sections.forEach((s) => {
      if (s.heading) children.push(para(s.heading, { spacing: { before: 240, after: 100 } }, { bold: true, size: 26 }));
      const rows = [new D.TableRow({ tableHeader: true, children: m.cols.map((c, i) => cell(c, i, { bold: true, fill: "EEF6FB" })) })];
      s.rows.forEach((r) => {
        rows.push(new D.TableRow({ cantSplit: true, children: r.cells.map((c, i) => cell(c, i)) }));
        if (r.report) rows.push(new D.TableRow({ children: [cell("التقرير: " + r.report, 0, { span: n, size: 18, color: "3B4A47", fill: "FCFCFD" })] }));
      });
      rows.push(new D.TableRow({ children: [
        cell("المجموع", 0, { span: 3, bold: true, fill: "F7F9FA" }),
        cell(s.totalPeriods, 3, { bold: true, fill: "F7F9FA" }),
        cell(s.totalHours, 4, { bold: true, fill: "F7F9FA" }),
        cell(s.note, 5, { span: n - 5, bold: true, fill: "F7F9FA" }),
      ] }));
      children.push(new D.Table({ rows, visuallyRightToLeft: true, width: { size: W, type: D.WidthType.DXA }, columnWidths: widths }));
    });
    if (m.grand) children.push(para(m.grand, { spacing: { before: 300 } }, { bold: true, size: 26 }));
    children.push(para((m.signLeft ? m.signLeft + "          " : "") + "توقيع الإدارة: ____________", { spacing: { before: 600 } }, { color: "5C6B68" }));

    // الشعار مدموج مسبقًا على خلفية بيضاء — هكذا يظهر بنفس الدرجة الباهتة في Word و LibreOffice و Google Docs
    let headers;
    const im = await loadWatermark();
    if (im) {
      const c = document.createElement("canvas");
      c.width = im.naturalWidth; c.height = im.naturalHeight;
      const cx = c.getContext("2d");
      cx.fillStyle = "#fff"; cx.fillRect(0, 0, c.width, c.height);
      cx.drawImage(im, 0, 0);
      const buf = await new Promise((ok) => c.toBlob((b) => b.arrayBuffer().then(ok), "image/png"));
      const wPx = 470, hPx = Math.round(wPx * im.naturalHeight / im.naturalWidth);
      headers = { default: new D.Header({ children: [new D.Paragraph({ children: [new D.ImageRun({
        data: buf, transformation: { width: wPx, height: hPx },
        floating: {
          horizontalPosition: { relative: D.HorizontalPositionRelativeFrom.PAGE, align: D.HorizontalPositionAlign.CENTER },
          verticalPosition: { relative: D.VerticalPositionRelativeFrom.PAGE, align: D.VerticalPositionAlign.CENTER },
          behindDocument: true, allowOverlap: true,
        },
      })] })] }) };
    }

    const doc = new D.Document({
      creator: "مركز بسمه", title: m.title,
      styles: { default: { document: { run: { font: FONT, rightToLeft: true } } } },
      sections: [{
        properties: { page: { size: { width: 11906, height: 16838 }, margin: { top: 1134, bottom: 1134, left: 1134, right: 1134 } } },
        headers,
        children,
      }],
    });
    return D.Packer.toBlob(doc);
  }

  const MIME_PDF = "application/pdf";
  const MIME_DOCX = "application/vnd.openxmlformats-officedocument.wordprocessingml.document";

  async function downloadReport(kind, entries, opts, filename) {
    const blob = kind === "word" ? await reportDocxBlob(entries, opts) : await reportPdfBlob(entries, opts);
    download(blob, filename);
  }

  function blobToBase64(blob) {
    return new Promise((ok, fail) => {
      const r = new FileReader();
      r.onload = () => ok(String(r.result).split(",")[1]);
      r.onerror = () => fail(new Error("تعذّر تجهيز الملف"));
      r.readAsDataURL(blob);
    });
  }

  // يرسل التقرير كمرفق بالبريد (من info@ma-academy.co.il عبر السيرفر). format: "pdf" | "word" | "both"
  const MAX_ATTACH = 4 * 1024 * 1024;
  async function emailReport(to, format, entries, opts, baseName) {
    const m = reportModel(entries, opts);
    const files = [];
    if (format === "pdf" || format === "both") files.push({ filename: baseName + ".pdf", mime: MIME_PDF, blob: await reportPdfBlob(entries, opts) });
    if (format === "word" || format === "both") files.push({ filename: baseName + ".docx", mime: MIME_DOCX, blob: await reportDocxBlob(entries, opts) });
    const size = files.reduce((a, f) => a + f.blob.size, 0);
    if (size > MAX_ATTACH) throw new Error("التقرير كبير جدًا للإرسال بالبريد — اختاروا فترة أقصر، أو Word بدل PDF، أو بدون نص التقارير.");
    const attachments = [];
    for (const f of files) attachments.push({ filename: f.filename, mime: f.mime, data: await blobToBase64(f.blob) });
    return adminCall("POST", "/admin/send-report", {
      to, subject: m.title, title: m.title, period: m.period, summary: m.summary, attachments,
    }, "تعذّر إرسال البريد");
  }

  // للتوافق مع صفحة المرشد
  function printMonthlyReport(entries, opts) {
    opts = opts || {};
    printReport(entries, { title: "تقرير ساعات عمل", period: "الشهر: " + (opts.month || ""),
      groupBy: opts.showEmail ? "counselor" : "none", showCounselor: !!opts.showEmail });
  }

  // كل ملفات التسجيلات (فواتير، تقارير ساعات، مرفقات قديمة) في ملف ZIP واحد — يحتاج JSZip
  async function downloadFilesZip(entries, zipName, onProgress) {
    if (!window.JSZip) throw new Error("مكتبة الضغط لم تُحمَّل — حدّثوا الصفحة.");
    const kinds = [["invoice_key", "invoice", "فاتورة"], ["hours_report_key", "hours_report", "تقرير-ساعات"], ["file_key", "file", "ملف"]];
    const jobs = [];
    entries.forEach((e) => kinds.forEach(([field, type, label]) => {
      if (e[field]) jobs.push({ e, type, label, key: e[field] });
    }));
    if (!jobs.length) throw new Error("لا توجد ملفات في التسجيلات المعروضة.");
    const zip = new JSZip();
    const clean = (s) => String(s || "").replace(/[\\/:*?"<>|]+/g, "-").trim() || "—";
    let done = 0, failed = 0;
    const queue = jobs.slice();
    async function worker() {
      while (queue.length) {
        const j = queue.shift();
        try {
          const { downloadUrl } = await requestDownloadUrl(j.e.id, j.type);
          const res = await fetch(downloadUrl);
          if (!res.ok) throw new Error();
          const original = j.key.split("/").pop().replace(/^[0-9a-f-]{36}-/, "");
          const path = `${clean(j.e.school)}/${clean(j.e.name || j.e.email)}/${j.e.date}_${j.label}_${clean(original)}`;
          zip.file(path, await res.blob());
        } catch (err) { failed++; }
        done++;
        if (onProgress) onProgress(done, jobs.length);
      }
    }
    await Promise.all([worker(), worker(), worker()]);
    if (failed === jobs.length) throw new Error("تعذّر تنزيل الملفات.");
    const blob = await zip.generateAsync({ type: "blob" });
    download(blob, zipName || "basma-files.zip");
    return { total: jobs.length, failed };
  }

  function sorted(entries) {
    return [...entries].sort((a, b) => (a.date + (a.start_time || "")).localeCompare(b.date + (b.start_time || "")));
  }

  function download(blob, filename) {
    const url = URL.createObjectURL(blob);
    const a = document.createElement("a");
    a.href = url; a.download = filename;
    document.body.appendChild(a); a.click(); document.body.removeChild(a);
    // تأخير الإلغاء — الإلغاء الفوري قد يُضيّع اسم الملف في Chrome
    setTimeout(() => URL.revokeObjectURL(url), 2000);
  }

  function csvEscape(val) {
    const s = String(val ?? "");
    return /[",\n\r]/.test(s) ? `"${s.replace(/"/g, '""')}"` : s;
  }

  function currentMonth() {
    const d = new Date();
    return `${d.getFullYear()}-${String(d.getMonth() + 1).padStart(2, "0")}`;
  }

  window.BasmaTimesheet = {
    fetchEntries, createEntry, uploadIfAny, uploadStandalone, requestDownloadUrl,
    totalHours, groupByCounselor, hoursBetween, exportCsv, printReport, printMonthlyReport,
    downloadFilesZip, currentMonth, fillTimeSelect, fetchSchools,
    PERIOD_MIN, MAX_PERIOD, periodName, fillPeriodSelect, periodsBetween, periodsToHours, entryPeriods, totalPeriods,
    periodsText, hoursText, durationText, totalText, spanLabel, num,
    adminListUsers, adminDeleteUser, adminCreateEntry, adminUpdateEntry, adminDeleteEntry,
    reportPdfBlob, reportDocxBlob, downloadReport, emailReport,
  };
})();
