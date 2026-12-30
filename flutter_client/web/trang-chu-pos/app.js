(function () {
  var $ = function (s, r) { return (r || document).querySelector(s); };
  var $$ = function (s, r) { return Array.prototype.slice.call((r || document).querySelectorAll(s)); };
  var calm = matchMedia('(prefers-reduced-motion: reduce)').matches;
  if (!calm && 'IntersectionObserver' in window) document.documentElement.classList.add('fx');

  /* Clip chỉ tải khi cần chiếu; thiếu clip thì vẫn còn ảnh bìa. */
  function play(v) {
    if (!v || calm) return;
    if (!v.src) v.src = v.dataset.src;
    var p = v.play(); if (p) p.catch(function () {});
  }
  function stop(v) { if (v && v.src) v.pause(); }

  /* Thanh trên */
  var top = $('.top');
  addEventListener('scroll', function () { top.classList.toggle('stuck', scrollY > 8); top.classList.toggle('past', scrollY > 480); }, { passive: true });
  $('.burger').onclick = function () { this.setAttribute('aria-expanded', top.classList.toggle('open')); };
  $$('.top nav a').forEach(function (a) { a.addEventListener('click', function () { top.classList.remove('open'); }); });

  /* Mở đầu: ba chữ điều khiển màn hình của máy */
  var words = $$('.words button'), mans = $$('.may .man'), cur = 0, clock = 0, heroSeen = true;
  function screen(i) {
    cur = i; clearTimeout(clock);
    words.forEach(function (b, k) {
      b.classList.remove('on'); if (k === i) { void b.offsetWidth; b.classList.add('on'); }
      b.classList.toggle('done', k < i); b.setAttribute('aria-pressed', k === i);
    });
    mans.forEach(function (m, k) { m.classList.toggle('on', k === i); });
    if (!calm && heroSeen) clock = setTimeout(function () { screen((cur + 1) % words.length); }, 4200);
  }
  words.forEach(function (b, i) { b.onclick = function () { screen(i); }; });
  screen(0);

  /* Một đơn, một tờ bill */
  var tour = $('.tour'), tabs = $$('.tour .tabs button'), prints = $$('.in'), films = $$('.phim-khung .phim'), phones = $$('.dt .ph'), at = -1, tourSeen = false, walk = 0, touched = false;
  function step(i) {
    if (i === at) return; at = i;
    tabs.forEach(function (b, k) { b.classList.toggle('on', k === i); b.setAttribute('aria-pressed', k === i); });
    prints.forEach(function (p, k) { p.classList.toggle('on', k <= i); p.classList.toggle('moi', k === i); });
    phones.forEach(function (p, k) { p.classList.toggle('on', k === i); });
    films.forEach(function (f, k) { f.classList.toggle('on', k === i); if (k !== i) stop($('video', f)); else if (tourSeen) play($('video', f)); });
  }
  function pinned() { return getComputedStyle($('.pin')).position === 'sticky'; }
  function track() {
    if (!pinned()) return;
    var r = tour.getBoundingClientRect(), k = Math.min(.9999, Math.max(0, -r.top / (r.height - innerHeight)));
    step(Math.floor(k * tabs.length));
  }
  tabs.forEach(function (b, i) {
    b.onclick = function () {
      touched = true;
      if (!pinned()) { var row = b.parentNode; row.scrollTo({ left: b.offsetLeft - row.offsetLeft - parseFloat(getComputedStyle(row).paddingLeft), behavior: 'smooth' }); return step(i); }
      scrollTo({ top: tour.offsetTop + (tour.offsetHeight - innerHeight) * (i + .3) / tabs.length, behavior: calm ? 'auto' : 'smooth' });
    };
  });
  var busy = false;
  addEventListener('scroll', function () { if (!busy) { busy = true; requestAnimationFrame(function () { busy = false; track(); }); } }, { passive: true });
  addEventListener('resize', track);
  step(0); track();

  /* Ngành hàng: bấm tên ngành để đổi ảnh và màn phần mềm; để yên thì tự lần lượt */
  var chon = $$('.chon button'), canh = $$('.canh article'), nganh = 0, seenNganh = false, luot = 0, tuChon = false;
  function open(i) {
    nganh = i; clearTimeout(luot);
    chon.forEach(function (b, k) { b.classList.toggle('on', k === i); b.setAttribute('aria-pressed', k === i); });
    canh.forEach(function (a, k) { a.classList.toggle('on', k === i); var v = $('video', a); if (k === i && seenNganh) play(v); else stop(v); });
    var row = $('.chon'); if (row.scrollWidth > row.clientWidth) row.scrollTo({ left: chon[i].offsetLeft - row.offsetLeft - parseFloat(getComputedStyle(row).paddingLeft), behavior: calm ? 'auto' : 'smooth' });
    if (seenNganh && !tuChon && !calm) luot = setTimeout(function () { open((nganh + 1) % canh.length); }, 5600);
  }
  chon.forEach(function (b, i) { b.setAttribute('aria-pressed', i === 0); b.onclick = function () { tuChon = true; open(i); }; });

  function count(el) {
    if (calm || el.done) return; el.done = 1;
    var end = +el.dataset.n, t0 = performance.now(), fmt = new Intl.NumberFormat('vi-VN');
    (function tick(t) {
      var k = Math.min(1, Math.max(0, (t - t0) / 1400)); k = 1 - Math.pow(1 - k, 3);
      el.textContent = fmt.format(Math.round(end * k / 1000) * 1000) + ' đ';
      if (k < 1) requestAnimationFrame(tick);
    })(t0);
  }

  if ('IntersectionObserver' in window) {
    new IntersectionObserver(function (es) { heroSeen = es[0].isIntersecting; if (heroSeen) screen(cur); else clearTimeout(clock); }, { threshold: .2 }).observe($('.hero'));

    new IntersectionObserver(function (es) {
      tourSeen = es[0].isIntersecting; clearInterval(walk);
      var v = $('video', films[Math.max(0, at)]); tourSeen ? play(v) : stop(v);
      if (tourSeen && !calm && !touched && !pinned()) walk = setInterval(function () { if (touched || at > 2) return clearInterval(walk); step(at + 1); }, 3600);
    }, { threshold: .25 }).observe($('.mach'));

    var see = new IntersectionObserver(function (es) {
      es.forEach(function (e) {
        if (e.isIntersecting) { e.target.classList.add('seen'); $$('[data-n]', e.target).forEach(count); }
        $$('video.auto', e.target).forEach(function (v) { e.isIntersecting ? play(v) : stop(v); });
        if (e.target.classList.contains('canh') && seenNganh !== e.isIntersecting) { seenNganh = e.isIntersecting; if (seenNganh) open(nganh); else { clearTimeout(luot); stop($('.on video', e.target)); } }
      });
    }, { threshold: .3 });
    $$('.watch').forEach(function (el) { see.observe(el); });

    /* Nền loang đổi sắc theo đoạn đang xem */
    var tone = new IntersectionObserver(function (es) {
      es.forEach(function (e) { if (e.isIntersecting) document.body.dataset.tone = e.target.dataset.t; });
    }, { rootMargin: '-50% 0px -50% 0px' });
    $$('[data-t]').forEach(function (x) { tone.observe(x); });
  }

  /* Dải chạy vô tận: nhân đôi nội dung */
  $$('.belt').forEach(function (b) {
    $$(':scope > *', b).forEach(function (n) { var c = n.cloneNode(true); c.setAttribute('aria-hidden', 'true'); b.appendChild(c); });
  });

  /* Video giới thiệu */
  var dlg = $('dialog'), film = $('dialog video');
  $$('[data-video]').forEach(function (b) { b.onclick = function () { if (!film.src) film.src = film.dataset.src; dlg.showModal(); film.play().catch(function () {}); }; });
  $('dialog button').onclick = function () { dlg.close(); };
  dlg.addEventListener('close', function () { film.pause(); });
  dlg.addEventListener('click', function (e) { if (e.target === dlg) dlg.close(); });

  /* ---- Nội dung chỉnh trong Super Admin (Nội dung trang chủ, Gói dịch vụ) ----
     HTML đã có sẵn nội dung; phần này chỉ thay khi máy chủ trả về dữ liệu, máy chủ không trả lời thì trang vẫn đủ. */
  function esc(s) { return String(s == null ? '' : s).replace(/&/g, '&amp;').replace(/</g, '&lt;').replace(/>/g, '&gt;').replace(/"/g, '&quot;'); }
  function get(u) { return fetch(u, { headers: { Accept: 'application/json' } }).then(function (r) { return r.ok ? r.json() : null; }).catch(function () { return null; }); }
  function list(raw) { try { var a = typeof raw === 'string' ? JSON.parse(raw) : raw; return Array.isArray(a) ? a : []; } catch (e) { return []; } }
  function money(v) { return Math.round(+v).toString().replace(/\B(?=(\d{3})+(?!\d))/g, '.') + ' đ'; }

  /* Bảng giá: dòng ngắn đi kèm đúng mô tả gốc của gói; Super Admin sửa mô tả hoặc khai điểm nổi bật thì hiện nội dung mới. */
  var SHORT = {
    'Đầy đủ chức năng bán hàng POS': ['Đủ chức năng bán hàng', 'Kho, công nợ, báo cáo'],
    'Đầy đủ chức năng bán hàng + chấm công tính lương cho Hộ kinh doanh': ['Đủ chức năng bán hàng', 'Chấm công, tính lương'],
    'Tất cả chức năng SBOX ( bán hàng, chấm công, tính lương, BHXH, KPI...)': ['Bán hàng, chấm công, lương', 'BHXH, KPI, giao việc']
  };
  function plans(a) {
    a = a.filter(function (p) { return (p.monthlyPrice != null || p.yearlyPrice != null) && /^(pos|both)$/.test(p.productLine || 'both'); });
    if (!a.length) return;
    function year(p) { return p.yearlyPrice != null ? +p.yearlyPrice : p.monthlyPrice * 12; }
    a.sort(function (x, y) { return year(x) - year(y); });
    var hot = a.filter(function (p) { return p.isFeatured === true; })[0];
    $('#plans').innerHTML = a.map(function (p) {
      var m = p.yearlyPrice == null, li = (p.highlights || []).length ? p.highlights.slice(0, 3) : (SHORT[String(p.description || '').trim()] || [p.description]).concat(p.maxUsers ? [p.maxUsers + ' người dùng'] : []);
      return '<article class="plan' + (p === hot ? ' hot' : '') + '">' + (p.badge || p === hot ? '<span class="tag">' + esc(p.badge || 'Nên chọn') + '</span>' : '') +
        '<div class="giay"><h3>' + esc(p.name) + '</h3><p class="amt"><b' + (p === hot ? ' class="sac"' : '') + '>' + money(m ? p.monthlyPrice : p.yearlyPrice) + '</b><small>' + (m ? 'mỗi tháng' : 'mỗi năm') + '</small></p><ul>' +
        li.filter(Boolean).map(function (x) { return '<li><svg class="ic"><use href="#ok"/></svg>' + esc(x) + '</li>'; }).join('') + '</ul>' +
        '<a class="btn' + (p === hot ? '' : ' ghost') + '" href="/register?package=' + encodeURIComponent(p.id) + '">Chọn gói này</a></div></article>';
    }).join('');
    $('#plans').style.setProperty('--cot', Math.min(4, a.length));
    var low = year(a[0]); if (low > 0) $('#moi-ngay').textContent = money(Math.ceil(low / 365 / 100) * 100);
    var tr = a.map(function (p) { return +p.trialDays || 0; }).sort(function (x, y) { return x - y; })[0];
    if (tr > 0 && !$('#mo-ta').dataset.admin) $('#mo-ta').textContent = tr + ' ngày, không cần thẻ.';
  }

  /* Máy bán kèm giá: chỉ hiện khi Super Admin khai báo. */
  function own(u) { try { return !!u && /(^|\.)sbox(hrm|pos)\.com$/.test(new URL(u, 'https://sboxpos.com').hostname); } catch (e) { return false; } }
  function gear(items) {
    items = items.filter(function (p) { return p.name && own(p.imageUrl); }).slice(0, 4);
    if (!items.length) return;
    var box = $('#gear'); box.hidden = false;
    box.innerHTML = items.map(function (p) {
      return '<a href="' + esc(own(p.link) ? p.link : '#lien-he') + '"><img src="' + esc(p.imageUrl) + '" alt="' + esc(p.name) + '" loading="lazy"><b>' + esc(p.name) + '</b><span class="pr">' + esc(String(p.price || '').trim().replace(/\s*(d|đ|vnđ|vnd)$/i, ' đ')) + '</span></a>';
    }).join('');
  }

  function contact(d) {
    var phone = d.technicalSupportPhone, n = String(phone || '').replace(/\D/g, ''), zalo = String(d.zaloUrl || phone || '').trim(), mail = d.technicalSupportEmail || d.feedbackEmail;
    if (n) {
      $$('a[href^="tel:"]').forEach(function (a) { a.href = 'tel:+84' + n.replace(/^(0|84)/, ''); });
      var so = n.length === 10 ? n.slice(0, 4) + ' ' + n.slice(4, 7) + ' ' + n.slice(7) : phone;
      $('.call .tel').textContent = so; $('.lh .g em').textContent = $('.lh .z em').textContent = ' ' + so;
      $('.lh .n').href = $('.lh .n').href.replace(/^sms:[^?]*/, 'sms:+84' + n.replace(/^(0|84)/, ''));
    }
    if (zalo) $$('a[href^="https://zalo.me"]').forEach(function (a) { a.href = /^https?:/.test(zalo) ? zalo : 'https://zalo.me/' + zalo.replace(/\D/g, ''); });
    if (mail) { $('#email').textContent = mail; $('#email').href = 'mailto:' + mail; $('.lh .e em').textContent = ' ' + mail; $('.lh .e').href = $('.lh .e').href.replace(/^mailto:[^?]*/, 'mailto:' + mail); }
    if (d.companyAddress) $('#dia-chi').textContent = d.companyAddress;
  }

  /* Tiêu đề, mô tả SEO ghi sẵn lúc deploy; cấu hình SEO trong Super Admin là của sboxhrm.com nên ở đây chỉ gắn mã đo của Google. */
  function measure(d) {
    var ver = String(d.googleSiteVerification || '').trim(), tag = String(d.googleTagId || '').trim();
    if (ver && ver.indexOf('__')) $$('meta[name="google-site-verification"]').forEach(function (m) { m.content = ver; });
    if (tag && tag.indexOf('__')) {
      var s = document.createElement('script'); s.async = true; s.src = 'https://www.googletagmanager.com/gtag/js?id=' + encodeURIComponent(tag); document.head.appendChild(s);
      window.dataLayer = window.dataLayer || []; window.gtag = function () { dataLayer.push(arguments); }; gtag('js', new Date()); gtag('config', tag, { send_page_view: true });
    }
  }

  Promise.all([get('/api/publicsettings'), get('/api/auth/publicservicepackages')]).then(function (r) {
    var d = r[0] && (r[0].data || r[0]) || {}, pk = r[1] && (r[1].data || r[1]);
    plans(Array.isArray(pk) ? pk : []); gear(list(d.landingProducts)); contact(d); measure(d);
  });

  /* Để lại số (mục Liên hệ) và nhắn tin (nút nổi): gửi về máy chủ, máy chủ báo Zalo cho SBOX. */
  $$('.de-so').forEach(function (lead) {
    lead.addEventListener('submit', function (ev) {
      ev.preventDefault();
      var box = lead.phone, btn = $('button', lead), msg = $('.tb', lead), note = lead.notes ? lead.notes.value.trim() : '', n = box.value.replace(/[^\d+]/g, '').replace(/^\+?84(?=\d{9,10}$)/, '0');
      if (/^[35789]\d{8}$/.test(n)) n = '0' + n;
      if (!/^0[2-9]\d{8,9}$/.test(n) && !/^\+[1-9]\d{8,14}$/.test(n)) { msg.textContent = 'Số điện thoại cần đủ 10 số, ví dụ 0912 345 678.'; box.focus(); return; }
      btn.disabled = true; msg.textContent = 'Đang gửi…';
      var from = ''; try { from = document.referrer ? new URL(document.referrer).host : ''; } catch (e) {}
      fetch('/api/public/leads', { method: 'POST', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify({ phone: n, notes: note ? 'Khách nhắn: ' + note : '', website: lead.website.value, page: '/', place: lead.getAttribute('data-cho') || 'Mục Liên hệ trang chủ', from: from }) })
        .then(function (r) { if (!r.ok) throw new Error(r.status === 429 ? 'Bạn gửi hơi nhanh, đợi một phút rồi bấm lại.' : ''); lead.classList.add('xong'); msg.textContent = note ? 'Đã nhận lời nhắn. SBOX liên hệ lại số ' + n + ' trong giờ làm việc.' : 'Đã nhận số ' + n + '. SBOX gọi lại trong giờ làm việc.'; })
        .catch(function (er) { btn.disabled = false; msg.textContent = er.message && !(er instanceof TypeError) ? er.message : 'Gửi chưa được, bạn thử lại hoặc gọi 0973 024 042.'; });
    });
  });

  /* Nút nổi. Điện thoại mở thẳng app gọi, tin nhắn, email. Máy tính thường không có các app đó: bấm Gọi, Email thì chép luôn
     số, địa chỉ; bấm Nhắn tin thì mở ô viết lời nhắn. Trình duyệt trong Facebook, Zalo hay chặn liên kết sms: nên cũng mở ô này. */
  var nhan = $('.nhan'), pc = matchMedia('(hover:hover) and (pointer:fine)'), trongApp = /FBA[NV]|Instagram|Zalo|TikTok|musical_ly|; wv\)/i.test(navigator.userAgent);
  $('.lh .n').addEventListener('click', function (e) {
    if (!nhan.showModal || !(pc.matches || trongApp)) return;
    e.preventDefault(); nhan.showModal(); (nhan.querySelector('.xong') ? $('button', nhan) : $('textarea', nhan)).focus();
  });
  $('button', nhan).onclick = function () { nhan.close(); };
  nhan.addEventListener('click', function (e) { if (e.target === nhan) nhan.close(); });
  $$('.lh .g,.lh .e').forEach(function (a) {
    a.addEventListener('click', function () {
      if (!pc.matches || !navigator.clipboard) return;
      var em = $('em', a), text = em.textContent.trim();
      if (/^đã chép/.test(text)) return;
      navigator.clipboard.writeText(text).then(function () { em.textContent = ' đã chép ' + text; setTimeout(function () { em.textContent = ' ' + text; }, 2500); }, function () {});
    });
  });

  /* Liên kết cũ: ?section=pricing (ứng dụng, thư mời) và #contact… của trang chủ trước đây. */
  var OLD = {
    pricing: 'bang-gia', banggia: 'bang-gia', devices: 'thiet-bi', thietbi: 'thiet-bi', contact: 'lien-he', guide: 'lien-he', features: 'tinh-nang',
    download: 'tai-app', downloads: 'tai-app', platforms: 'tai-app', platform: 'tai-app', 'nen-tang': 'tai-app', faq: 'hoi-dap', screenshots: 'man-hinh', reports: 'man-hinh',
    'mo-hinh': 'nganh', industries: 'nganh', 'giai-phap': 'nganh', articles: 'doc-them', videos: 'doc-them', video: 'doc-them', 'pos-attendance': 'tinh-nang'
  };
  function jump() {
    var key = (/[?&]section=([^&#]+)/.exec(location.search) || [])[1], h = location.hash.slice(1), id = (location.hash ? OLD[h] : OLD[String(key || '').toLowerCase()]) || h;
    var el = id && document.getElementById(id); if (!el) return;
    setTimeout(function () { el.scrollIntoView({ behavior: 'instant', block: 'start' }); }, 120);
  }
  jump(); addEventListener('hashchange', function () { if (OLD[location.hash.slice(1)]) jump(); });
})();
