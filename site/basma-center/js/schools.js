// قائمة المدارس + حقل اختيار مع بحث — مركز بسمه
// لإضافة مدرسة: أضيفوا سطرًا داخل القائمة ثم انشروا الموقع (deploy.ps1)
(function () {
  const SCHOOLS = [
    "مدرسة دراكا للعلوم والقيادة – كفر قاسم",
    "مدرسة ج'مشا الابتدائية",
    "مدرسة عمال الأخوّة متعددة المجالات",
    "المدرسة الشاملة جفعات الفريديس",
    "مدرسة النجاح – الطيرة",
    "مدرسة كفر قاسم السابعة",
    "مدرسة أورط للهندسة والعلوم – اللد",
    "مدرسة الغزالي الابتدائية – كفر قاسم",
    "مدرسة ابن سينا – الرملة",
    "مدرسة عمر بن الخطاب – قلنسوة",
    "مدرسة الزهراء – اللد",
    "مدرسة المنار – كفر قاسم",
    "مدرسة المجد – أحمد أبو ...",
    "مدرسة السلام الرسمية – قلنسوة",
    "مدرسة المستقبل – جلجولية",
    "مدرسة أجيال",
    "مدرسة عتيد المجد الشاملة – المرحلة الثانوية",
    "مدرسة العلوم والثانوية – جلجولية",
    "المدرسة الإعدادية أ – الطيرة",
    "مدرسة عتيد النجاح للعلوم",
    "مدرسة دار الحكمة – عتيد",
    "المدرسة الإعدادية ب – الطيرة",
    "مدرسة عمال الجديدة – الطيرة",
    "مدرسة برانكو فايس العربية – مدرسة ثانوية",
    "مدرسة برانكو فايس – الرملة",
    "مدرسة عمال متعددة المجالات – الطيبة",
    "المدرسة الثانوية البلدية الثانية عشرة",
    "المدرسة الشاملة شغف",
    "مدرسة ابن خلدون – كفر قاسم",
    "مدرسة ابن رشد الابتدائية – الطيبة",
    "مدرسة العمرية الابتدائية – الرملة",
    "مدرسة الرازي الابتدائية – اللد",
    "مدرسة الشاملة أ – شفاعمرو",
    "مدرسة أجيال – جلجولية",
    "مدرسة الأندلس – باقة الغربية",
    "مدرسة الغزالي – الطيرة",
    "مدرسة الراشدية – قلنسوة",
    "مدرسة الشافعية – باقة الغربية",
    "مدرسة زيمر",
    "مدرسة السلام – الطيبة",
    "مدرسة الخوارزمي الابتدائية – الطيبة",
    "المدرسة الإعدادية السلام – جسر الزرقاء",
    "المدرسة التكنولوجية – شقيب السلام",
    "مدرسة الفنون شقמים عوز – سديروت",
    "مدرسة الأمل – الرملة",
    "مدرسة الدهراوات – الجبل",
    "مدرسة الهلال – عرعرة",
    "مدرسة الزهراء – قلنسوة",
    "مدرسة الحياة – كفر قاسم",
    "مدرسة المجد – الطيرة",
    "مدرسة السلام – قلنسوة",
    "مدرسة الغزالي – الطيبة",
    "مدرسة العمرية – كفر قاسم",
    "مدرسة العمرية – الرملة",
    "مدرسة بيت حنينا – القدس",
    "مدرسة و – الطيرة",
    "مدرسة زين – كفر قاسم",
    "المدرسة التكنولوجية – الفريديس",
    "مدرسة عمر بن الخطاب الابتدائية – كفر برا",
    "مدرسة عمال المهنية – رهط",
    "مدرسة مفتان – الطيرة",
    "مدرسة عمال الأخوّة",
    "المدرسة الثانوية – إكسال",
    "المدرسة الإعدادية ابن سينا – قلنسوة",
    "المدرسة الإعدادية للعلوم – جلجولية",
    "مدرسة حطيفات يورام طهارليف – كفار سابا",
    "مدرسة آل الإيمان",
    "مدرسة برطعة الابتدائية",
    "المدرسة الثانوية الشاملة عتيد النجاح للعلوم",
    "مدرسة نبراس – زيمر",
    "مدرسة ابن رشد – قلنسوة",
    "مدرسة صهيب – الطيبة",
    "المدرسة الثانوية الشاملة – الفريديس"
  ];

  // توحيد الكتابة للبحث: أ/إ/آ = ا، ة = ه، ى = ي، بدون تشكيل وشرطات
  function norm(s) {
    return String(s || "")
      .replace(/[\u064B-\u0652\u0640]/g, "")
      .replace(/[أإآ]/g, "ا").replace(/ة/g, "ه").replace(/ى/g, "ي")
      .replace(/[–—\-_'"،,.]/g, " ").replace(/\s+/g, " ").trim().toLowerCase();
  }

  // مدارس أُضيفت كنص حر وحُفظت في تسجيلات (من السيرفر) أو في هذه الجلسة
  const known = [];
  function addKnown(names) {
    (names || []).forEach((n) => { n = String(n || "").trim(); if (n) known.push(n); });
  }
  // قائمة موحّدة: القائمة الأساسية أولًا، ثم المضافة — بدون تكرار (حتى مع اختلاف الهمزة/التاء المربوطة)
  function merged(extra) {
    const seen = new Set(), out = [];
    SCHOOLS.concat(known, extra || []).forEach((s) => {
      const k = norm(s); if (!k || seen.has(k)) return; seen.add(k); out.push(String(s).trim());
    });
    return out;
  }

  let cssDone = false;
  function addCss() {
    if (cssDone) return; cssDone = true;
    const st = document.createElement("style");
    st.textContent = `
      .sp-wrap{position:relative}
      .sp-list{position:absolute;top:calc(100% + 4px);right:0;left:0;z-index:50;background:#fff;border:1.5px solid rgba(42,143,199,.25);
        border-radius:10px;box-shadow:0 10px 28px rgba(28,46,43,.12);max-height:260px;overflow-y:auto;display:none}
      .sp-list.open{display:block}
      .sp-item{padding:9px 12px;font-size:13.5px;cursor:pointer;border-bottom:1px solid rgba(42,143,199,.08)}
      .sp-item:last-child{border-bottom:none}
      .sp-item.active,.sp-item:hover{background:rgba(42,143,199,.08)}
      .sp-item mark{background:rgba(116,184,44,.25);color:inherit;border-radius:3px}
      .sp-empty{padding:10px 12px;font-size:12.5px;color:#5c6b68}`;
    document.head.appendChild(st);
  }

  // يحوّل <input> عادي إلى حقل اختيار مع بحث. extra: أسماء إضافية (مثلاً مدارس من تسجيلات سابقة)
  function attachSchoolPicker(input, extra) {
    addCss();
    const all = () => merged(extra ? extra() : []);
    const wrap = document.createElement("div");
    wrap.className = "sp-wrap";
    input.parentNode.insertBefore(wrap, input);
    wrap.appendChild(input);
    const list = document.createElement("div");
    list.className = "sp-list";
    wrap.appendChild(list);
    input.setAttribute("autocomplete", "off");
    if (!input.placeholder) input.placeholder = "اكتبوا للبحث أو اختاروا من القائمة";
    let items = [], active = -1;

    function render() {
      const q = norm(input.value);
      const words = q ? q.split(" ") : [];
      items = all().filter((s) => { const n = norm(s); return words.every((w) => n.includes(w)); });
      active = -1;
      if (!items.length) {
        list.innerHTML = `<div class="sp-empty">مدرسة جديدة — ستُضاف إلى القائمة بعد الحفظ.</div>`;
      } else {
        list.innerHTML = items.map((s, i) => `<div class="sp-item" data-i="${i}">${esc(s)}</div>`).join("");
      }
      list.classList.add("open");
    }
    function pick(i) {
      if (items[i] == null) return;
      input.value = items[i];
      close();
      input.dispatchEvent(new Event("change"));
    }
    function close() { list.classList.remove("open"); active = -1; }
    function highlight() {
      list.querySelectorAll(".sp-item").forEach((el, i) => el.classList.toggle("active", i === active));
      const el = list.querySelector(".sp-item.active");
      if (el) el.scrollIntoView({ block: "nearest" });
    }

    input.addEventListener("focus", render);
    input.addEventListener("input", render);
    input.addEventListener("keydown", (e) => {
      if (!list.classList.contains("open")) { if (e.key === "ArrowDown") render(); return; }
      if (e.key === "ArrowDown") { e.preventDefault(); active = Math.min(active + 1, items.length - 1); highlight(); }
      else if (e.key === "ArrowUp") { e.preventDefault(); active = Math.max(active - 1, 0); highlight(); }
      else if (e.key === "Enter" && active >= 0) { e.preventDefault(); pick(active); }
      else if (e.key === "Escape") close();
    });
    // mousedown بدل click — حتى لا يُغلق blur القائمة قبل الاختيار
    list.addEventListener("mousedown", (e) => {
      const el = e.target.closest(".sp-item");
      if (el) { e.preventDefault(); pick(Number(el.dataset.i)); }
    });
    input.addEventListener("blur", () => setTimeout(close, 120));
  }

  function esc(s) {
    const d = document.createElement("div");
    d.textContent = s ?? "";
    return d.innerHTML;
  }

  window.BasmaSchools = { list: SCHOOLS, attachSchoolPicker, norm, addKnown };
})();
