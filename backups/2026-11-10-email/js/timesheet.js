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
    const res = await fetch(`${API_BASE}${path}`, opts);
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

  // تقرير ساعات قابل للطباعة / الحفظ كـ PDF من نافذة الطباعة في المتصفح
  // opts: { title, period, groupBy: "counselor" | "school" | "none", includeReports, showCounselor }
  function printReport(entries, opts) {
    opts = opts || {};
    const list = sorted(entries);
    const esc = (s) => String(s ?? "").replace(/[&<>"]/g, (c) => ({ "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;" }[c]));
    const who = (e) => e.name || e.email || "";
    const groups = {};
    list.forEach((e) => {
      const k = opts.groupBy === "school" ? (e.school || "—") : opts.groupBy === "counselor" ? who(e) : "";
      (groups[k] = groups[k] || []).push(e);
    });
    const showWho = opts.showCounselor && opts.groupBy !== "counselor";
    const cols = ["التاريخ", "من الحصة", "حتى الحصة", "الحصص", "الساعات"]
      .concat(showWho ? ["المرشد/ة"] : [])
      .concat(opts.groupBy === "school" ? [] : ["المدرسة"])
      .concat(["الصف/الطالب/المجموعة"]);
    const sections = Object.keys(groups).sort().map((k) => {
      const rows = groups[k];
      const people = new Set(rows.map(who)).size;
      const body = rows.map((e) => {
        const cells = [esc(e.date), esc(spanFrom(e) || "—"), esc(spanTo(e) || "—"), num(entryPeriods(e)), num(e.hours)]
          .concat(showWho ? [esc(who(e))] : [])
          .concat(opts.groupBy === "school" ? [] : [esc(e.school)])
          .concat([esc(e.group || "—")]);
        const main = `<tr>${cells.map((c) => `<td>${c}</td>`).join("")}</tr>`;
        return opts.includeReports && e.report
          ? main + `<tr class="rep"><td colspan="${cols.length}"><b>التقرير:</b> ${esc(e.report)}</td></tr>`
          : main;
      }).join("");
      return `
        <section>
          ${k ? `<h2>${opts.groupBy === "school" ? "المدرسة: " : ""}${esc(k)}</h2>` : ""}
          <table>
            <thead><tr>${cols.map((c) => `<th>${c}</th>`).join("")}</tr></thead>
            <tbody>${body}</tbody>
            <tfoot><tr><td colspan="3">المجموع</td><td>${num(totalPeriods(rows))}</td><td>${num(totalHours(rows))}</td>
              <td colspan="${cols.length - 5}">${rows.length} أيام عمل${opts.groupBy === "school" ? ` · ${people} مرشدين` : ""}</td></tr></tfoot>
          </table>
        </section>`;
    }).join("");

    const html = `<!DOCTYPE html><html lang="ar" dir="rtl"><head><meta charset="UTF-8">
      <title>${esc(opts.title || "تقرير ساعات")} — مركز بسمه</title>
      <link href="https://fonts.googleapis.com/css2?family=Cairo:wght@400;700;800&display=swap" rel="stylesheet">
      <style>
        body{font-family:'Cairo',sans-serif;color:#1c2e2b;margin:32px}
        header{display:flex;justify-content:space-between;align-items:flex-end;border-bottom:3px solid #2A8FC7;padding-bottom:12px;margin-bottom:22px;gap:16px}
        h1{font-size:20px;margin:0} header p{margin:0;color:#5c6b68;font-size:13px}
        h2{font-size:15px;margin:22px 0 8px}
        table{width:100%;border-collapse:collapse;font-size:12.5px;page-break-inside:auto}
        tr{page-break-inside:avoid}
        th,td{border:1px solid #d5e3ec;padding:6px 8px;text-align:right;vertical-align:top}
        th{background:#eef6fb} tfoot td{font-weight:800;background:#f7f9fa}
        tr.rep td{background:#fcfcfd;color:#3b4a47;font-size:12px;white-space:pre-wrap;line-height:1.7}
        .grand{margin-top:22px;font-weight:800;font-size:15px}
        .sign{margin-top:48px;display:flex;justify-content:space-between;font-size:13px;color:#5c6b68}
        @media print{body{margin:12mm}}
      </style></head><body>
      <header><div><h1>${esc(opts.title || "تقرير ساعات عمل")} — مركز بسمه</h1><p>${esc(opts.period || "")}</p></div>
      <p>الحصة = ${PERIOD_MIN} دقيقة<br>تاريخ الإصدار: ${new Date().toLocaleDateString("en-GB")}</p></header>
      ${list.length ? sections : "<p>لا توجد تسجيلات مطابقة.</p>"}
      ${list.length && Object.keys(groups).length > 1 ? `<p class="grand">المجموع الكلي: ${esc(totalText(list))} · ${list.length} أيام عمل</p>` : ""}
      <div class="sign"><span>${opts.showCounselor ? "" : "توقيع المرشد/ة: ____________"}</span><span>توقيع الإدارة: ____________</span></div>
      <script>window.onload=function(){setTimeout(function(){window.print()},400)}<\/script>
      </body></html>`;
    const w = window.open("", "_blank");
    if (!w) { alert("يرجى السماح بالنوافذ المنبثقة لهذا الموقع لعرض التقرير."); return; }
    w.document.open(); w.document.write(html); w.document.close();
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
  };
})();
