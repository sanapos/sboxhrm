using System.Text;
using ZKTecoADMS.Domain.Entities;

namespace ZKTecoADMS.Api.Seo;

/// <summary>
/// Các chỗ để lại số trên trang SEO. Bước một chỉ hỏi số điện thoại; gửi xong mới hỏi thêm một câu (không bắt buộc),
/// lượt gửi thêm được ghép vào đúng liên hệ vừa tạo. Tất cả về /api/public/leads → Super Admin và Zalo Bot.
/// Không dùng cửa sổ tự bật lên: Google hạ hạng trang che nội dung trên điện thoại, và hộp thoại chỉ mở khi khách bấm.
/// </summary>
public static partial class SeoPages
{
    const string Tel = "tel:+84973024042";
    const string ZaloChat = "https://zalo.me/0973024042";
    const string Mail = "support@sboxhrm.com";

    static string Icon(string d) => $"<svg class=\"ic\" viewBox=\"0 0 24 24\" aria-hidden=\"true\">{d}</svg>";
    static readonly string ArrowIcon = Icon("<path d=\"M5 12h14M13 6l6 6-6 6\"/>");
    static readonly string PhoneIcon = Icon("<path d=\"M22 16.9v3a2 2 0 0 1-2.2 2 19.8 19.8 0 0 1-8.6-3.1 19.5 19.5 0 0 1-6-6A19.8 19.8 0 0 1 2.1 4.2 2 2 0 0 1 4.1 2h3a2 2 0 0 1 2 1.7c.1 1 .4 1.9.7 2.8a2 2 0 0 1-.5 2.1L8.1 9.9a16 16 0 0 0 6 6l1.3-1.3a2 2 0 0 1 2.1-.4c.9.3 1.8.6 2.8.7a2 2 0 0 1 1.7 2z\"/>");

    static string Consent(SiteInfo s) =>
        $"<p class=\"note\">Bấm gửi là bạn đồng ý để SBOX gọi tư vấn. <a href=\"{s.Privacy}\">Chính sách bảo mật</a></p>";

    const string HoneyPot = "<div class=\"hp\" aria-hidden=\"true\"><input name=\"website\" tabindex=\"-1\" autocomplete=\"off\"></div>";
    const string PhoneInput = "<input name=\"phone\" type=\"tel\" placeholder=\"Số điện thoại / Zalo\" aria-label=\"Số điện thoại hoặc Zalo\" required inputmode=\"tel\" autocomplete=\"tel\">";

    static string Hidden(string name, string? value) => string.IsNullOrEmpty(value) ? "" : $"<input type=\"hidden\" name=\"{name}\" value=\"{E(value)}\">";

    /// <summary>Form đầy đủ (trang tính năng, bảng giá, lắp đặt, tài liệu).</summary>
    static string LeadForm(string id, string endpoint, string button, string? plan = null, bool withNote = false, string? place = null) => $"""
<form class="lead-form" id="{id}" data-endpoint="{E(endpoint)}" novalidate>
<div class="row">{PhoneInput}<input name="name" placeholder="Tên của bạn" aria-label="Tên của bạn" autocomplete="name"></div>
<input name="company" placeholder="Tên doanh nghiệp / cửa hàng" aria-label="Tên doanh nghiệp hoặc cửa hàng" autocomplete="organization">
{(plan == null ? "" : $"<input type=\"hidden\" name=\"interestedPlan\" value=\"{E(plan)}\">")}{Hidden("place", place)}
{(withNote ? "<textarea name=\"notes\" rows=\"3\" placeholder=\"Số nhân viên, số chi nhánh, thiết bị đang dùng…\" aria-label=\"Ghi chú\"></textarea>" : "")}
{HoneyPot}<button class="btn" type="submit">{E(button)}</button>
<p class="msg" role="status"></p>
</form>
""";

    /// <summary>Form một ô: chỉ số điện thoại.</summary>
    static string QuickForm(SiteInfo s, string endpoint, string button, string place, string? plan, bool inline = true) => $"""
<form class="lead-form" data-endpoint="{E(endpoint)}" novalidate>
{(inline ? "<div class=\"one\">" : "")}{PhoneInput}<button class="btn" type="submit">{E(button)}</button>{(inline ? "</div>" : "")}
{Hidden("interestedPlan", plan)}{Hidden("place", place)}{HoneyPot}<p class="msg" role="status"></p>
{Consent(s)}
</form>
""";

    static string Avatar(SiteInfo s) => s.Code == "pos"
        ? "<img class=\"av\" src=\"/trang-chu-pos/v/thu-ngan.webp\" alt=\"\" width=\"60\" height=\"60\" loading=\"lazy\">"
        : "<img class=\"av\" src=\"/trang-chu-hrm/v/ngan.webp\" alt=\"\" width=\"60\" height=\"60\" loading=\"lazy\">";

    /// <summary>Ô mời giữa bài: bài hướng dẫn có file Excel thì mời tải file, còn lại hỏi đúng việc của bài.</summary>
    static string AskBox(SiteInfo s, SeoArticle a, bool allowFile)
    {
        var file = allowFile ? SeoMedia.ResourceFor(s.Code, a.Slug, a.Title, a.Category) : null;
        if (file != null)
            return $"""
<div class="ask" id="tai-file"><div class="h"><span class="xl" aria-hidden="true">XLSX</span><div><b>{E(file.Title)}</b><span>{E(file.Description)}</span></div></div>
{QuickForm(s, "/api/public/resources/" + file.Slug, "Tải miễn phí", "Tải file giữa bài", null)}</div>

""";
        var ask = SeoMedia.AskFor(s.Code, a.Slug, a.Category);
        return $"""
<div class="ask"><div class="h">{Avatar(s)}<div><b>{E(ask.Title)}</b><span>{E(ask.Text)}</span></div></div>
{QuickForm(s, "/api/public/leads", ask.Button, "Ô giữa bài", a.Title)}</div>

""";
    }

    /// <summary>Câu hỏi bấm chọn. <paramref name="note"/>: câu gửi kèm vào tin Zalo, {0} là ý đã chọn.</summary>
    static string Chips(string legend, string note, params string[] options)
    {
        var sb = new StringBuilder($"<fieldset class=\"chips\"><legend>{E(legend)}</legend>");
        foreach (var o in options) sb.Append($"<label><input type=\"radio\" name=\"need\" value=\"{E(string.Format(note, o))}\"><span>{E(o)}</span></label>");
        return sb.Append("</fieldset>").ToString();
    }

    static string NeedChips(SiteInfo s) => s.Code == "pos"
        ? Chips("Bạn đang cần gì?", "Cần: {0}", "Báo giá phần mềm", "Mua máy bán hàng, máy in", "Xem thử phần mềm", "Đổi từ phần mềm khác")
        : Chips("Bạn đang cần gì?", "Cần: {0}", "Báo giá phần mềm", "Mua, lắp máy chấm công", "Nối máy đang có", "Xem thử phần mềm");

    /// <summary>Khối để lại số cuối trang.</summary>
    static string LeadPanel(SiteInfo s, string? plan, string place, string? title = null)
    {
        var photo = s.Code == "pos"
            ? "<img src=\"/trang-chu-pos/v/thu-ngan.webp\" alt=\"Thu ngân dùng SBOX POS tại quầy\" loading=\"lazy\" width=\"600\" height=\"914\">"
            : "<img src=\"/trang-chu-hrm/v/ngan.webp\" alt=\"Nhân viên tư vấn SBOX\" loading=\"lazy\" width=\"540\" height=\"840\">";
        return $"""
<section class="panel" id="tu-van"><div class="l"><h2>{E(title ?? "Để lại số, SBOX gọi lại")}</h2><p>SBOX gọi trong giờ làm việc, tư vấn theo đúng việc của bạn.</p>
<form class="lead-form" id="tu-van-form" data-endpoint="/api/public/leads" novalidate>
{NeedChips(s)}
<div class="row">{PhoneInput}<input name="name" placeholder="Tên của bạn" aria-label="Tên của bạn" autocomplete="name"></div>
{Hidden("interestedPlan", plan)}{Hidden("place", place)}{HoneyPot}
<button class="btn" type="submit">Gọi lại cho tôi</button><p class="msg" role="status"></p>{Consent(s)}
</form>
<p class="alt">Cần ngay: <a href="{Tel}">gọi 0973 024 042</a> hoặc <a href="{ZaloChat}">nhắn Zalo</a></p></div><div class="r">{photo}</div></section>

""";
    }

    /// <summary>Lời mời gọn cho trang đã có form riêng.</summary>
    static string Cta(SiteInfo s) => $"""
<section class="cta"><h2>{E(s.CtaTitle)}</h2><p>{E(s.CtaText)}</p><a class="btn" href="/register">Đăng ký miễn phí</a><a class="btn ghost" href="{Tel}" data-goi="Khối cuối trang">Để SBOX gọi lại</a></section>
""";

    /// <summary>
    /// Liên hệ nhanh, luôn hiện: máy tính là cột nút nổi bên phải, điện thoại là thanh dưới. Trang chủ (home-hrm.html, home-pos.html)
    /// dùng cùng khối này. Trên máy tính «Nhắn tin» mở ô viết lời nhắn gửi về SBOX vì máy thường không có app nhắn tin.
    /// </summary>
    static string QuickContact(SiteInfo s) => $"""
<nav class="lh" aria-label="Liên hệ nhanh">
<a class="k g" href="{Tel}"><i>{PhoneIcon}</i><span>Gọi<em> 0973 024 042</em></span></a>
<a class="k z" href="{ZaloChat}" target="_blank" rel="noopener"><i aria-hidden="true">Zalo</i><span>Zalo<em> 0973 024 042</em></span></a>
<a class="k n" data-nhan="Nút nổi Nhắn tin" href="sms:{Tel[4..]}?&amp;body={Uri.EscapeDataString("Tôi cần tư vấn " + s.Brand)}"><i><svg class="ic" viewBox="0 0 24 24" aria-hidden="true"><path d="M4 5h16v11H9.500L5 20v-4H4z"/><path d="M8.300 10.500h.01M12 10.500h.01M15.700 10.500h.01"/></svg></i><span>Nhắn tin<em> cho SBOX</em></span></a>
<a class="k e" href="mailto:{Mail}?subject={Uri.EscapeDataString("Tôi cần tư vấn " + s.Brand)}"><i><svg class="ic" viewBox="0 0 24 24" aria-hidden="true"><path d="M5 5.500h14a1.500 1.500 0 0 1 1.500 1.500v10a1.500 1.500 0 0 1-1.500 1.500H5A1.500 1.500 0 0 1 3.500 17V7A1.500 1.500 0 0 1 5 5.500z"/><path d="m4.200 7.500 7.800 5.700 7.800-5.700"/></svg></i><span>Email<em> {Mail}</em></span></a>
<button class="btn" type="button" data-goi="Thanh dưới màn hình">Để lại số</button>
</nav>
""";

    /// <summary>Hộp thoại «gọi lại» và câu hỏi thêm sau khi gửi, dùng chung mọi trang.</summary>
    static string LeadDialog(SiteInfo s)
    {
        var more = s.Code == "pos"
            ? Chips("Bạn bán hàng gì?", "Ngành: {0}", "Quán ăn, cà phê", "Bán lẻ, tạp hóa", "Spa, salon, gym", "Karaoke, bi-a, lưu trú")
            : Chips("Công ty có bao nhiêu người?", "Quy mô: {0} người", "Dưới 20", "20 đến 100", "Trên 100");
        return $"""
{QuickContact(s)}
<dialog class="goi" id="goi-lai" aria-labelledby="goi-t"><div class="in"><h2 id="goi-t">SBOX gọi lại cho bạn</h2><p id="goi-p">Chỉ cần số điện thoại. SBOX gọi trong giờ làm việc.</p>
<form class="lead-form" data-endpoint="/api/public/leads" novalidate><textarea name="notes" rows="4" maxlength="500" placeholder="Bạn cần SBOX giúp gì?" aria-label="Lời nhắn" hidden></textarea>{PhoneInput}<input type="hidden" name="interestedPlan" value=""><input type="hidden" name="place" value="">{HoneyPot}<button class="btn" type="submit">Gọi lại cho tôi</button><p class="msg" role="status"></p>{Consent(s)}</form></div>
<button class="x" type="button" aria-label="Đóng">{Icon("<path d=\"M6 6l12 12M18 6L6 18\"/>")}</button></dialog>
<template id="hoi-them"><form class="lead-form" data-endpoint="/api/public/leads" data-more novalidate>{more}<div class="one"><input name="name" placeholder="Tên của bạn" aria-label="Tên của bạn" autocomplete="name"><button class="btn ghost" type="submit">Gửi thêm</button></div><p class="msg" role="status"></p></form></template>
{LeadScript}
""";
    }

    const string LeadScript = """
<script>
(function () {
  var d = document, w = window, calm = w.matchMedia && matchMedia('(prefers-reduced-motion:reduce)').matches, box = {};
  try { box = w.sessionStorage; } catch (e) { }
  function $(s, r) { return (r || d).querySelector(s); }
  function $$(s, r) { return [].slice.call((r || d).querySelectorAll(s)); }
  function el(tag, cls, text) { var n = d.createElement(tag); if (cls) n.className = cls; if (text) n.textContent = text; return n; }

  /* Khách vào từ đâu (Google, Facebook…): ghi một lần khi vào trang đầu tiên, gửi kèm khi để lại số. */
  try {
    if (!box.sbox_tu) {
      var ref = d.referrer ? new URL(d.referrer).host : '', utm = /[?&]utm_source=([^&]+)/.exec(location.search);
      box.sbox_tu = utm ? decodeURIComponent(utm[1]) : ref && ref !== location.host ? ref : 'mở thẳng trang';
    }
  } catch (e) { }

  function phone(v) {
    var n = String(v || '').replace(/[^\d+]/g, '').replace(/^\+?84(?=\d{9,10}$)/, '0');
    if (/^[35789]\d{8}$/.test(n)) n = '0' + n;
    return /^0[2-9]\d{8,9}$/.test(n) || /^\+[1-9]\d{8,14}$/.test(n) ? n : '';
  }
  function show(n) { return n.length === 10 ? n.slice(0, 4) + ' ' + n.slice(4, 7) + ' ' + n.slice(7) : n; }

  function say(f, text, bad) { var m = $('.msg', f); m.textContent = text; m.className = 'msg' + (bad ? ' err' : ''); }

  function thanks(f, data, url) {
    var b = el('div', 'done'), ok = el('div', 'ok'), more = $('#hoi-them');
    ok.innerHTML = '<svg viewBox="0 0 44 44" aria-hidden="true"><path d="M13 23l6.5 6.5L31 17"/></svg>';
    ok.appendChild(el('span', '', f.hasAttribute('data-more') ? 'Cảm ơn bạn, SBOX đã ghi thêm.' : url ? 'File đang tải xuống' : 'Đã nhận số ' + show(data.phone)));
    b.setAttribute('role', 'status'); b.appendChild(ok);
    if (url) {
      var p = el('p', '', 'Chưa thấy file? '), a = el('a', '', 'Bấm để tải lại'); a.href = url; p.appendChild(a); b.appendChild(p);
    }
    if (!f.hasAttribute('data-more') && more) {
      if (!url) b.appendChild(el('p', '', 'SBOX gọi lại trong giờ làm việc. Chọn thêm một ý để người gọi chuẩn bị trước:'));
      var g = more.content.firstElementChild.cloneNode(true);
      g.dataset.phone = data.phone; g.dataset.plan = data.interestedPlan || ''; g.dataset.place = data.place || '';
      if (data.name) $('[name=name]', g).value = data.name;
      b.appendChild(g); wire(g);
    }
    f.parentNode.replaceChild(b, f);
  }

  function wire(f) {
    var ph = $('[name=phone]', f);
    if (ph && !ph.value && box.sbox_so) ph.value = show(box.sbox_so);
    if (ph) ph.addEventListener('input', function () { ph.classList.remove('bad'); });
    f.addEventListener('submit', function (e) {
      e.preventDefault();
      var btn = $('button[type=submit]', f), data = {}, n;
      new FormData(f).forEach(function (v, k) { data[k] = String(v).trim(); });
      if (f.hasAttribute('data-more')) {
        if (!data.need && !data.name) { say(f, 'Chọn một ý hoặc ghi tên bạn.', true); return; }
        data.phone = f.dataset.phone; data.interestedPlan = f.dataset.plan; data.place = f.dataset.place;
      }
      n = phone(data.phone);
      if (!n) { say(f, 'Số điện thoại cần đủ 10 số, ví dụ 0912 345 678.', true); if (ph) { ph.classList.add('bad'); ph.focus(); } return; }
      if (data.notes && f.closest('dialog')) data.notes = 'Khách nhắn: ' + data.notes;
      data.phone = n; data.page = location.pathname; data.from = box.sbox_tu || '';
      btn.disabled = true; say(f, 'Đang gửi…');
      fetch(f.getAttribute('data-endpoint'), { method: 'POST', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify(data) })
        .then(function (r) {
          if (r.status === 429) throw new Error('Bạn gửi hơi nhanh, đợi một phút rồi bấm lại.');
          return r.json().catch(function () { return {}; }).then(function (j) { if (!r.ok || j.isSuccess === false) throw new Error(j.message || 'Gửi chưa được, bạn thử lại hoặc gọi 0973 024 042.'); return j; });
        })
        .then(function (j) {
          var url = j.data && j.data.downloadUrl;
          try { box.sbox_so = n; } catch (e) { }
          (w.dataLayer = w.dataLayer || []).push({ event: 'generate_lead', place: data.place || '', page: data.page });
          thanks(f, data, url);
          if (url) location.href = url;
        })
        .catch(function (x) { btn.disabled = false; say(f, x instanceof TypeError ? 'Mất kết nối, bạn thử lại hoặc gọi 0973 024 042.' : x.message, true); });
    });
  }
  $$('form.lead-form').forEach(wire);

  /* Nút nổi trên máy tính: thường không có app gọi, email gắn sẵn nên bấm vào thì chép luôn số, địa chỉ. */
  var pc = matchMedia('(hover:hover) and (pointer:fine)');
  $$('.lh .g,.lh .e').forEach(function (a) {
    a.addEventListener('click', function () {
      if (!pc.matches || !navigator.clipboard) return;
      var em = $('em', a), text = em.textContent.trim();
      if (/^đã chép/.test(text)) return;
      navigator.clipboard.writeText(text).then(function () { em.textContent = ' đã chép ' + text; setTimeout(function () { em.textContent = ' ' + text; }, 2500); }, function () { });
    });
  });

  /* Hộp thoại gọi lại: chỉ mở khi khách bấm. Trình duyệt cũ không có <dialog> thì đi theo liên kết sẵn có. */
  var dlg = $('#goi-lai');
  if (dlg && dlg.showModal) {
    var first = $('form', dlg).cloneNode(true);
    var open = function (b, chat) {
      var f = $('form.lead-form', dlg);
      if (!f || f.hasAttribute('data-more')) { var old = $('.done', dlg); if (old) { f = first.cloneNode(true); old.parentNode.replaceChild(f, old); wire(f); } }
      $('[name=interestedPlan]', f).value = b.getAttribute('data-plan') || ($('h1') || {}).textContent || '';
      $('[name=place]', f).value = b.getAttribute(chat ? 'data-nhan' : 'data-goi');
      $('#goi-t').textContent = chat ? 'Nhắn cho SBOX' : 'SBOX gọi lại cho bạn';
      $('#goi-p').textContent = chat ? 'SBOX liên hệ lại theo số bạn để, trong giờ làm việc.' : 'Chỉ cần số điện thoại. SBOX gọi trong giờ làm việc.';
      $('button[type=submit]', f).textContent = chat ? 'Gửi lời nhắn' : 'Gọi lại cho tôi';
      var t = $('textarea', f); t.hidden = !chat; if (!chat) t.value = '';
      dlg.showModal(); (chat ? t : $('[name=phone]', f)).focus();
    };
    $$('[data-goi]').forEach(function (b) { b.addEventListener('click', function (e) { e.preventDefault(); open(b); }); });
    /* Điện thoại mở thẳng app tin nhắn. Trình duyệt trong Facebook, Zalo hay chặn liên kết sms: nên mở ô viết như máy tính. */
    var trongApp = /FBA[NV]|Instagram|Zalo|TikTok|musical_ly|; wv\)/i.test(navigator.userAgent);
    $$('[data-nhan]').forEach(function (b) { b.addEventListener('click', function (e) { if (pc.matches || trongApp) { e.preventDefault(); open(b, true); } }); });
    $('.x', dlg).addEventListener('click', function () { dlg.close(); });
    dlg.addEventListener('click', function (e) { if (e.target === dlg) dlg.close(); });
  } else $$('button[data-goi]').forEach(function (b) { b.addEventListener('click', function () { location.href = 'tel:+84973024042'; }); });

  /* Clip mở bài: chỉ tải sau khi trang đã hiện xong, không tải khi khách bật tiết kiệm dữ liệu hoặc giảm chuyển động. */
  var net = navigator.connection || {};
  if (!calm && !net.saveData && !/2g/.test(net.effectiveType || '') && w.IntersectionObserver) w.addEventListener('load', function () {
    setTimeout(function () {
      $$('.art[data-clip]').forEach(function (a) {
        var v = d.createElement('video');
        v.muted = v.loop = v.playsInline = true; v.setAttribute('playsinline', ''); v.setAttribute('aria-hidden', 'true'); v.tabIndex = -1; v.src = a.getAttribute('data-clip');
        var at = +a.getAttribute('data-at') || 0;
        v.addEventListener('loadedmetadata', function () { if (at) v.currentTime = at; });
        v.addEventListener('timeupdate', function () { if (v.currentTime >= at) a.classList.add('on'); });
        a.appendChild(v);
        new IntersectionObserver(function (es) { if (es[0].isIntersecting) { var p = v.play(); if (p) p.catch(function () { }); } else v.pause(); }).observe(a);
      });
    }, 500);
  });

  /* Hiện dần: chỉ hình, thẻ và ô liên hệ còn nằm dưới màn đầu. Chữ, bảng, công thức của bài luôn hiện sẵn. */
  if (!calm && w.IntersectionObserver) {
    var io = new IntersectionObserver(function (es) {
      es.forEach(function (x) { if (x.isIntersecting) { x.target.classList.add('in'); io.unobserve(x.target); } });
    }, { rootMargin: '99999px 0px -6% 0px' });
    d.documentElement.classList.add('fx');
    $$('.fig,.ask,.tn a,.card,.panel,.cta,.plan,.res,.gcard').forEach(function (n, i) {
      if (n.getBoundingClientRect().top < w.innerHeight) return;
      if (/card|plan|res/.test(n.className)) n.style.transitionDelay = i % 3 * 80 + 'ms';
      n.classList.add('rv'); io.observe(n);
    });
  }

  /* Vạch tiến độ đọc và mục lục sáng theo đoạn đang đọc. */
  var body = $('.content'), bar = $('.prog'), links = $$('.muc a'), heads = links.map(function (a) { return d.getElementById(a.getAttribute('href').slice(1)); }), muc = $('.muc'), at = -1, wait;
  function tick() {
    wait = 0;
    var r = body.getBoundingClientRect(), span = r.height - w.innerHeight * .6;
    if (bar) bar.style.transform = 'scaleX(' + Math.max(0, Math.min(1, (120 - r.top) / Math.max(1, span))) + ')';
    var on = -1; heads.forEach(function (h, i) { if (h && h.getBoundingClientRect().top < 170) on = i; });
    links.forEach(function (a, i) { a.classList.toggle('on', i === on); });
    if (on !== at && muc && muc.scrollHeight > muc.clientHeight + 4) muc.scrollTop = on < 0 ? 0 : links[on].offsetTop - muc.clientHeight / 2;
    at = on;
  }
  if (body && (bar || links.length)) { w.addEventListener('scroll', function () { if (!wait) wait = requestAnimationFrame(tick); }, { passive: true }); tick(); }
})();
</script>
""";
}
