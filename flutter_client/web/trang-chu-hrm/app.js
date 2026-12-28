(function () {
  var $ = function (s, r) { return (r || document).querySelector(s); };
  var $$ = function (s, r) { return Array.prototype.slice.call((r || document).querySelectorAll(s)); };
  var calm = matchMedia('(prefers-reduced-motion: reduce)').matches;
  var root = document.documentElement;
  if (!calm && 'IntersectionObserver' in window) root.classList.add('fx');

  /* Clip chỉ tải khi cần chiếu; thiếu clip thì vẫn còn ảnh bìa. */
  function play(v, fromStart) {
    if (!v || calm) return;
    if (!v.src) v.src = v.dataset.src;
    if (fromStart) try { v.currentTime = 0; } catch (e) {}
    var p = v.play(); if (p) p.catch(function () {});
  }
  function stop(v) { if (v && v.src) v.pause(); }

  /* Thanh trên */
  var top = $('.top');
  addEventListener('scroll', function () { top.classList.toggle('stuck', scrollY > 8); top.classList.toggle('past', scrollY > 480); }, { passive: true });
  $('.burger').onclick = function () { this.setAttribute('aria-expanded', top.classList.toggle('open')); };
  $$('.top nav a').forEach(function (a) { a.addEventListener('click', function () { top.classList.remove('open'); }); });

  /* Mở đầu: bốn khung nối tiếp */
  var panes = $$('.pane'), cur = -1, timer = 0, heroSeen = true;
  function count(el) {
    var end = +el.dataset.n, t0 = performance.now(), fmt = new Intl.NumberFormat('vi-VN');
    if (calm) return;
    (function step(t) {
      var k = Math.min(1, Math.max(0, (t - t0 - 800) / 1100)); k = 1 - Math.pow(1 - k, 3);
      el.textContent = fmt.format(Math.round(end * k / 1000) * 1000) + ' đ';
      if (k < 1) requestAnimationFrame(step);
    })(t0);
  }
  function go(i) {
    cur = i; clearTimeout(timer);
    panes.forEach(function (p, k) {
      var on = k === i, v = $('video', p);
      p.classList.toggle('on', on); p.classList.toggle('done', k < i);
      p.setAttribute('aria-pressed', on);
      if (on) { play(v, true); $$('[data-n]', p).forEach(count); } else { stop(v); }
    });
    if (!calm && heroSeen) timer = setTimeout(function () { go((cur + 1) % panes.length); }, 5000);
  }
  panes.forEach(function (p, i) {
    var v = $('video', p);
    v.addEventListener('playing', function () { p.classList.add('play'); });
    p.addEventListener('click', function () { go(i); });
  });
  go(0);

  /* Khối vào khung nhìn: bật hiệu ứng, chiếu clip; ra khỏi thì dừng */
  if ('IntersectionObserver' in window) {
    new IntersectionObserver(function (es) {
      heroSeen = es[0].isIntersecting;
      if (heroSeen) { if (cur >= 0) go(cur); } else { clearTimeout(timer); stop($('.pane.on video')); }
    }, { threshold: .25 }).observe($('.hero-strip'));
    var see = new IntersectionObserver(function (es) {
      es.forEach(function (e) {
        e.target.classList.toggle('live', e.isIntersecting);
        if (e.isIntersecting) e.target.classList.add('seen');
        $$('video.auto', e.target).forEach(function (v) { e.isIntersecting ? play(v) : stop(v); });
        if (e.isIntersecting && e.target.id === 'ai') ask();
      });
    }, { threshold: .3 });
    $$('.watch').forEach(function (el) { see.observe(el); });
  }

  /* Từ ca đến lương */
  var tour = $('.tour'), btns = $$('.steps button'), shots = $$('.shot'), at = -1;
  function show(i) {
    if (i === at) return; at = i;
    btns.forEach(function (b, k) { b.classList.toggle('on', k === i); b.setAttribute('aria-pressed', k === i); });
    shots.forEach(function (s, k) { s.classList.toggle('on', k === i); });
  }
  function pinned() { return getComputedStyle($('.pin')).position === 'sticky'; }
  function track() {
    if (!pinned()) return;
    var r = tour.getBoundingClientRect(), span = r.height - innerHeight;
    var k = Math.min(.9999, Math.max(0, -r.top / span)) * btns.length;
    show(Math.floor(k));
    btns.forEach(function (b, i) { b.style.setProperty('--p', Math.min(1, Math.max(0, k - i))); });
  }
  btns.forEach(function (b, i) {
    b.onclick = function () {
      if (!pinned()) { var row = b.parentNode; row.scrollTo({ left: b.offsetLeft - row.offsetLeft - 20, behavior: 'smooth' }); return show(i); }
      var span = tour.offsetHeight - innerHeight;
      scrollTo({ top: tour.offsetTop + span * (i + .3) / btns.length, behavior: calm ? 'auto' : 'smooth' });
    };
  });
  var busy = false;
  addEventListener('scroll', function () { if (!busy) { busy = true; requestAnimationFrame(function () { busy = false; track(); }); } }, { passive: true });
  addEventListener('resize', track);
  show(0); track();

  /* Ngành nghề */
  var film = $('.film'), tabs = $$('.jobs [role=tab]'), figs = $$('.film figure');
  function job(i) {
    if (figs[i].classList.contains('on')) return;
    figs.forEach(function (f, k) {
      f.classList.toggle('was', f.classList.contains('on')); f.classList.remove('on');
      if (k !== i) stop($('video', f));
    });
    void film.offsetWidth;
    figs[i].classList.remove('was'); figs[i].classList.add('on');
    film.classList.remove('go'); void film.offsetWidth; film.classList.add('go');
    tabs.forEach(function (t, k) { t.setAttribute('aria-selected', k === i); t.tabIndex = k === i ? 0 : -1; });
    play($('video', figs[i]), true);
  }
  tabs.forEach(function (t, i) {
    t.onclick = function () { job(i); };
    if (matchMedia('(hover:hover) and (min-width:901px)').matches) t.onmouseenter = function () { job(i); };
    t.onkeydown = function (e) {
      var d = { ArrowDown: 1, ArrowRight: 1, ArrowUp: -1, ArrowLeft: -1 }[e.key]; if (!d) return;
      e.preventDefault(); var n = (i + d + tabs.length) % tabs.length; job(n); tabs[n].focus();
    };
  });

  /* Trợ lý AI gõ chữ */
  var asked = false;
  function ask() {
    if (asked) return; asked = true;
    var q = $('.chat .q'), a = $('.chat .a'), text = q.textContent;
    if (calm) return;
    q.textContent = ''; q.classList.add('caret'); a.style.visibility = 'hidden';
    var i = 0, t = setInterval(function () {
      q.textContent = text.slice(0, ++i);
      if (i >= text.length) {
        clearInterval(t);
        setTimeout(function () {
          q.classList.remove('caret'); a.style.visibility = '';
          if (a.animate) a.animate([{ opacity: 0, transform: 'translateY(14px)' }, { opacity: 1, transform: 'none' }], { duration: 450, easing: 'ease-out' });
          $$('i', a).forEach(function (b, k) { if (b.animate) b.animate([{ transform: 'scaleX(0)' }, { transform: 'none' }], { duration: 700, delay: 200 + k * 130, fill: 'backwards', easing: 'ease-out' }); });
        }, 500);
      }
    }, 55);
  }

  /* Xấp đơn tự duyệt */
  var stack = $('.stack');
  if (stack && !calm) setInterval(function () {
    if (!stack.closest('.live')) return;
    var s = $$('.slip', stack).sort(function (a, b) { return a.style.getPropertyValue('--k') - b.style.getPropertyValue('--k'); });
    s[0].classList.add('out');
    s.slice(1).forEach(function (x, k) { x.style.setProperty('--k', k); x.classList.toggle('front', k === 0); });
    setTimeout(function () { s[0].style.transition = 'none'; s[0].style.setProperty('--k', s.length - 1); s[0].classList.remove('out', 'front'); void s[0].offsetWidth; s[0].style.transition = ''; }, 720);
  }, 2600);

  /* Dải chạy vô tận: nhân đôi nội dung */
  $$('.belt').forEach(function (b) {
    $$(':scope > *', b).forEach(function (n) { var c = n.cloneNode(true); c.setAttribute('aria-hidden', 'true'); b.appendChild(c); });
  });

  /* Nền loang đổi sắc theo đoạn đang xem */
  if ('IntersectionObserver' in window) {
    var tone = new IntersectionObserver(function (es) {
      es.forEach(function (e) { if (e.isIntersecting) document.body.dataset.tone = e.target.dataset.t; });
    }, { rootMargin: '-50% 0px -50% 0px' });
    $$('[data-t]').forEach(function (x) { tone.observe(x); });
  }

  /* Video giới thiệu */
  var dlg = $('dialog'), film90 = $('dialog video');
  $$('[data-video]').forEach(function (b) { b.onclick = function () { if (!film90.src) film90.src = film90.dataset.src; dlg.showModal(); film90.play().catch(function () {}); }; });
  $('dialog button').onclick = function () { dlg.close(); };
  dlg.addEventListener('close', function () { film90.pause(); });
  dlg.addEventListener('click', function (e) { if (e.target === dlg) dlg.close(); });

  /* ---- Nội dung chỉnh trong Super Admin (Nội dung trang chủ, Gói dịch vụ) ----
     HTML đã có sẵn nội dung; phần này chỉ thay khi máy chủ trả về dữ liệu, máy chủ không trả lời thì trang vẫn đủ. */
  function esc(s) { return String(s == null ? '' : s).replace(/&/g, '&amp;').replace(/</g, '&lt;').replace(/>/g, '&gt;').replace(/"/g, '&quot;'); }
  function get(u) { return fetch(u, { headers: { Accept: 'application/json' } }).then(function (r) { return r.ok ? r.json() : null; }).catch(function () { return null; }); }
  function list(raw) { try { var a = typeof raw === 'string' ? JSON.parse(raw) : raw; return Array.isArray(a) ? a : []; } catch (e) { return []; } }
  function isPos(o) { return /sbox pos|print agent|pos-android|in ấn|bán hàng/i.test(typeof o === 'string' ? o : JSON.stringify(o)); }
  function posName(o) { return /sbox pos/i.test(typeof o === 'string' ? o : JSON.stringify(o)); }
  function vn(iso) { var d = new Date(iso); return iso && !isNaN(d) ? ('0' + d.getDate()).slice(-2) + '/' + ('0' + (d.getMonth() + 1)).slice(-2) + '/' + d.getFullYear() : ''; }

  /* Bảng giá. Ba dòng ngắn đi kèm đúng danh sách tính năng gốc (mã băm); Super Admin sửa danh sách thì hiện ba dòng đầu của danh sách mới. */
  var SHORT = {
    l3tvhk: ['Kết nối 1 máy chấm công', 'Tính công theo ca', 'Báo cáo tổng hợp'],
    '1agm7cq': ['GPS, khuôn mặt, WiFi', 'Kết nối 1 máy chấm công', 'Lịch làm việc'],
    f7f7k8: ['Không giới hạn nhân viên', 'Không giới hạn máy', 'Lương, BHXH, KPI'],
    '1j573mw': ['Sản lượng, KPI sản xuất', 'Chấm cơm', 'Bảng tin nội bộ']
  };
  function hash(s) { var x = 5381; for (var i = 0; i < s.length; i++) x = (x * 33 ^ s.charCodeAt(i)) >>> 0; return x.toString(36); }
  function plans(items) {
    if (!items.length) return;
    $('#plans').innerHTML = items.map(function (p) {
      var f = (p.features || []).map(String), li = SHORT[hash(f.join('|'))] || f.slice(0, 3);
      var price = String(p.price || ''), from = /^từ\s+/i.test(price), unit = String(p.unit || '').trim();
      price = price.replace(/^từ\s+/i, '');
      if (/^đ/.test(unit)) { price += ' đ'; unit = unit.slice(1); }
      unit = unit.replace(/^\/\s*năm$/, 'mỗi năm').replace(/^\/\s*tháng$/, 'mỗi tháng').replace(/^\/\s*tháng · (.+)\/năm$/, 'mỗi tháng, $1 mỗi năm') + (from ? ', giá từ' : '');
      var hot = p.highlight === true, tag = p.badge || (hot ? 'Phổ biến' : '');
      return '<article class="plan' + (hot ? ' hot' : '') + '">' + (tag ? '<span class="tag">' + esc(tag) + '</span>' : '') +
        '<h3>' + esc(String(p.name || '').replace(/\bSX$/, 'sản xuất')) + '</h3><p class="amt"><b>' + esc(price) + '</b><small>' + esc(unit) + '</small></p><ul>' +
        li.map(function (x) { return '<li><svg class="ic"><use href="#ok"/></svg>' + esc(x) + '</li>'; }).join('') + '</ul>' +
        '<a class="btn' + (hot ? '' : ' ghost') + '" href="' + (p.contactOnly ? '#lien-he' : esc(p.href || '/register')) + '">' + (p.contactOnly ? 'Liên hệ tư vấn' : 'Chọn gói này') + '</a></article>';
    }).join('');
    $('#plans').style.setProperty('--cot', Math.min(4, items.length));
  }
  function money(v) { return Math.round(+v).toString().replace(/\B(?=(\d{3})+(?!\d))/g, '.') + ' đ'; }
  function fromPackages(a) {
    return a.filter(function (p) { return (p.monthlyPrice != null || p.yearlyPrice != null) && /^(hrm|both)$/.test(p.productLine || 'both'); }).map(function (p) {
      var m = p.monthlyPrice != null, f = (p.highlights || []).length ? p.highlights : (p.modules || []).map(function (x) { return x.displayName || x.name; });
      return {
        name: p.name, price: money(m ? p.monthlyPrice : p.yearlyPrice), unit: m ? '/tháng' + (p.yearlyPrice != null ? ' · ' + money(p.yearlyPrice) + '/năm' : '') : '/năm',
        features: (p.trialDays > 0 ? ['Dùng thử ' + p.trialDays + ' ngày'] : []).concat(f), highlight: p.isFeatured === true, badge: p.badge, href: '/register?package=' + encodeURIComponent(p.id)
      };
    });
  }

  /* Máy chấm công: giữ ba máy đã có ảnh tách nền, cập nhật giá; máy bị gỡ khỏi danh sách thì thay bằng máy khác. */
  function slug(n) { return String(n || '').trim().toLowerCase().replace(/đ/g, 'd').normalize('NFD').replace(/[\u0300-\u036f]/g, '').replace(/[^a-z0-9]+/g, '-').replace(/^-+|-+$/g, ''); }
  function vnd(p) { return String(p || '').trim().replace(/\s*(d|đ|vnđ|vnd)$/i, ' đ'); }
  function own(u) { try { return !!u && /(^|\.)sbox(hrm|pos)\.com$/.test(new URL(u, 'https://sboxhrm.com').hostname); } catch (e) { return false; } }
  function gear(items) {
    if (!items.length) return;
    var box = $('#gear'), by = {};
    items.forEach(function (p) { by[slug(p.name)] = p; });
    $$('a', box).forEach(function (a) {
      var p = by[a.dataset.slug];
      if (!p) return a.remove();
      delete by[a.dataset.slug];
      if (p.price) $('.pr', a).textContent = vnd(p.price);
    });
    Object.keys(by).slice(0, Math.max(0, 3 - box.children.length)).forEach(function (k) {
      var p = by[k], face = /khuôn mặt|face/i.test([p.name, p.sub, p.specs].join(' '));
      var a = document.createElement('a'); a.dataset.slug = k; a.href = own(p.link) ? p.link : '/lap-dat-may-cham-cong/san-pham/' + k;
      a.innerHTML = '<span class="im"><img src="' + esc(own(p.imageUrl) ? p.imageUrl : '/images/devices/device-' + (face ? 'face' : 'fingerprint') + '.svg') + '" alt="' + esc(p.name) + '" loading="lazy"></span><b>' + esc(p.name) + '</b><span class="pr">' + esc(vnd(p.price)) + '</span>';
      box.appendChild(a);
    });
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

  function seo(d) {
    function set(sel, val, attr) { if (val) $$(sel).forEach(function (x) { x.setAttribute(attr || 'content', val); }); }
    if (d.seoMetaTitle) document.title = d.seoMetaTitle;
    set('meta[name="description"]', d.seoMetaDescription); set('meta[name="keywords"]', d.seoMetaKeywords);
    set('link[rel="canonical"],link[hreflang]', d.seoCanonicalUrl, 'href'); set('meta[property="og:url"]', d.seoCanonicalUrl);
    set('meta[property="og:title"],meta[name="twitter:title"]', d.seoOgTitle || d.seoMetaTitle);
    set('meta[property="og:description"],meta[name="twitter:description"]', d.seoOgDescription || d.seoMetaDescription);
    set('meta[property="og:image"],meta[name="twitter:image"]', d.seoOgImage);
    var ver = String(d.googleSiteVerification || '').trim(), tag = String(d.googleTagId || '').trim();
    if (ver && ver.indexOf('__')) set('meta[name="google-site-verification"]', ver);
    if (tag && tag.indexOf('__')) {
      var s = document.createElement('script'); s.async = true; s.src = 'https://www.googletagmanager.com/gtag/js?id=' + encodeURIComponent(tag); document.head.appendChild(s);
      window.dataLayer = window.dataLayer || []; window.gtag = function () { dataLayer.push(arguments); }; gtag('js', new Date()); gtag('config', tag, { send_page_view: true });
    }
  }

  function faq(items) {
    items = items.filter(function (x) { return (x.q || x.question) && !posName(x); });
    if (!items.length) return;
    $('#qa').innerHTML = items.map(function (x) { return '<details><summary>' + esc(x.q || x.question) + '</summary><p>' + esc(x.a || x.answer) + '</p></details>'; }).join('');
    try {
      var ld = $('script[type="application/ld+json"]'), g = JSON.parse(ld.textContent);
      g['@graph'].forEach(function (n) { if (n['@type'] === 'FAQPage') n.mainEntity = items.map(function (x) { return { '@type': 'Question', name: x.q || x.question, acceptedAnswer: { '@type': 'Answer', text: x.a || x.answer || '' } }; }); });
      ld.textContent = JSON.stringify(g);
    } catch (e) {}
  }

  /* File cài đặt: hai APK có sẵn, thêm mục Super Admin khai báo (trừ mục của SBOX POS). */
  function files(items) {
    var ul = $('#files'), extra = items.filter(function (x) { return !isPos(x) && !/sbox-hrm/.test(x.url || ''); });
    if (!extra.length) return;
    $$('li', ul).slice(2).forEach(function (x) { x.remove(); });
    extra.forEach(function (x) {
      var u = !x.url || x.url === '#contact' ? '#lien-he' : x.url, li = document.createElement('li');
      li.innerHTML = '<a href="' + esc(u) + '"><b>' + esc(x.title || 'Tải về') + '</b><small>' + esc(u === '#lien-he' ? (x.version || x.badge || '') + ', liên hệ để nhận file' : x.version || x.desc || '') + '</small></a>';
      ul.appendChild(li);
    });
  }
  var filesAsked = false;
  $('#tai-file').addEventListener('toggle', function () {
    if (filesAsked) return; filesAsked = true;
    var small = $$('#files small');
    get('/downloads/sbox-hrm-release.json').then(function (d) { if (d && d.versionName) small[0].textContent = 'Android 7 trở lên, bản ' + d.versionName + (vn(d.publishedAt) ? ' ngày ' + vn(d.publishedAt) : ''); });
    get('/api/app/pos-android-release').then(function (b) { var d = b && (b.data || b); if (d && d.versionName) small[1].textContent = 'Android 6 trở lên, bản ' + d.versionName + (vn(d.publishedAt) ? ' ngày ' + vn(d.publishedAt) : ''); });
  });

  Promise.all([get('/api/publicsettings'), get('/api/auth/publicservicepackages')]).then(function (r) {
    var d = r[0] && (r[0].data || r[0]) || {}, pk = r[1] && (r[1].data || r[1]);
    var priced = fromPackages(Array.isArray(pk) ? pk : []);
    plans(priced.length ? priced : list(d.landingPricingJson));
    gear(list(d.landingProducts)); files(list(d.landingDownloadsJson)); faq(list(d.landingFaqJson)); contact(d); seo(d);
    if (d.landingHeroTitle && !posName(d.landingHeroTitle)) $('#tieu-de').textContent = d.landingHeroTitle;
    if (d.landingHeroSubtext && !posName(d.landingHeroSubtext)) $('#mo-ta').textContent = d.landingHeroSubtext;
    try { var g = JSON.parse(d.landingVideoGuide); if (g.url) $('#video-hd').href = g.url; } catch (e) { if (/^https?:/.test(d.landingVideoGuide || '')) $('#video-hd').href = d.landingVideoGuide; }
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
    pricing: 'bang-gia', banggia: 'bang-gia', devices: 'lap-dat', thietbi: 'lap-dat', contact: 'lien-he', guide: 'lien-he', features: 'tinh-nang',
    download: 'tai-file', downloads: 'tai-file', platforms: 'tai-app', platform: 'tai-app', faq: 'hoi-dap', screenshots: 'man-hinh', reports: 'man-hinh',
    'mo-hinh': 'nganh', industries: 'nganh', 'giai-phap': 'tinh-nang', 'nen-tang': 'tai-app', articles: 'doc-them'
  };
  function jump() {
    var key = (/[?&]section=([^&#]+)/.exec(location.search) || [])[1], h = location.hash.slice(1), id = (location.hash ? OLD[h] : OLD[String(key || '').toLowerCase()]) || h;
    if (/^videos?$/.test(location.hash ? h : key || '')) id = 'doc-them';
    var el = id && document.getElementById(id); if (!el) return;
    if (id === 'tai-file') { el.open = true; el = $('#tai-app'); }
    setTimeout(function () { el.scrollIntoView({ behavior: 'auto', block: 'start' }); }, 120);
  }
  jump(); addEventListener('hashchange', function () { if (OLD[location.hash.slice(1)]) jump(); });
})();
