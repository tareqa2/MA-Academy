// منطق مشترك بين timesheet.html (مرشد) و admin.html (إدارة) — مركز بسمه
(function () {
  const API_BASE = window.BASMA_API_CONFIG.baseUrl;

  function authHeaders() {
    const token = sessionStorage.getItem("basma_id_token");
    return { Authorization: "Bearer " + token };
  }

  async function fetchEntries(month) {
    const url = `${API_BASE}/entries?month=${encodeURIComponent(month)}`;
    const res = await fetch(url, { headers: authHeaders() });
    if (!res.ok) throw new Error("تعذّر تحميل التسجيلات");
    return res.json();
  }

  async function createEntry({ date, hours, school, fileKey }) {
    const res = await fetch(`${API_BASE}/entries`, {
      method: "POST",
      headers: { ...authHeaders(), "Content-Type": "application/json" },
      body: JSON.stringify({ date, hours, school, fileKey: fileKey || null }),
    });
    if (!res.ok) {
      const err = await res.json().catch(() => ({}));
      throw new Error(err.error || "تعذّر حفظ التسجيل");
    }
    return res.json();
  }

  async function requestUploadUrl(filename) {
    const res = await fetch(`${API_BASE}/upload-url`, {
      method: "POST",
      headers: { ...authHeaders(), "Content-Type": "application/json" },
      body: JSON.stringify({ filename }),
    });
    if (!res.ok) throw new Error("تعذّر تجهيز رفع الملف");
    return res.json(); // { uploadUrl, fileKey }
  }

  async function uploadFileToS3(uploadUrl, file) {
    const res = await fetch(uploadUrl, { method: "PUT", body: file });
    if (!res.ok) throw new Error("تعذّر رفع الملف");
  }

  async function requestDownloadUrl(entryId) {
    const res = await fetch(`${API_BASE}/entries/${entryId}/download-url`, {
      headers: authHeaders(),
    });
    if (!res.ok) throw new Error("تعذّر تجهيز رابط التنزيل");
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

  function exportCsv(entries, opts) {
    opts = opts || {};
    const showEmail = !!opts.showEmail;
    const headerRow = showEmail
      ? ["المرشد", "التاريخ", "الساعات", "المدرسة"]
      : ["التاريخ", "الساعات", "المدرسة"];
    const rows = entries.map((e) => {
      const row = showEmail ? [e.email, e.date, e.hours, e.school] : [e.date, e.hours, e.school];
      return row.map(csvEscape).join(",");
    });
    const csv = "﻿" + [headerRow.join(","), ...rows].join("\r\n");
    const blob = new Blob([csv], { type: "text/csv;charset=utf-8;" });
    const url = URL.createObjectURL(blob);
    const a = document.createElement("a");
    a.href = url;
    a.download = `basma-hours-${opts.month || "report"}.csv`;
    document.body.appendChild(a);
    a.click();
    document.body.removeChild(a);
    URL.revokeObjectURL(url);
  }

  function csvEscape(val) {
    const s = String(val ?? "");
    return /[",\n]/.test(s) ? `"${s.replace(/"/g, '""')}"` : s;
  }

  function currentMonth() {
    const d = new Date();
    return `${d.getFullYear()}-${String(d.getMonth() + 1).padStart(2, "0")}`;
  }

  window.BasmaTimesheet = {
    fetchEntries,
    createEntry,
    requestUploadUrl,
    uploadFileToS3,
    requestDownloadUrl,
    totalHours,
    groupByCounselor,
    exportCsv,
    currentMonth,
  };
})();
