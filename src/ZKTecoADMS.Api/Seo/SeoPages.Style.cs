namespace ZKTecoADMS.Api.Seo;

/// <summary>
/// Kiểu dáng chung của mọi trang SEO, cùng bộ màu và phông với trang chủ mới: nền trắng pha loang màu nhạt,
/// nút pha màu, chữ để ngoài ảnh. CSS nằm ngay trong trang (không thêm lượt tải chặn hiển thị).
/// </summary>
public static partial class SeoPages
{
    /// <summary>Phông trang chủ mới đã có trên từng tên miền (/trang-chu-hrm/f, /trang-chu-pos/f).</summary>
    static string FontBase(SiteInfo s) => $"/trang-chu-{s.Code}/f/bvp-";

    static string Tokens(SiteInfo s) => s.Code == "pos"
        ? "--c:#0b7a82;--cd:#0a5f63;--t:#0d2a2a;--m:#456160;--b:#d3e3df;--bg:#f3faf8;--pha:linear-gradient(112deg,#0a7f52,#0b7d86 50%,#2b6fc6);--nhat:linear-gradient(112deg,#e2faec,#dff3fb);--vien:linear-gradient(112deg,#a9e4c6,#a9d5ee);--l1:#c9f5de;--l2:#c8eef6;--l3:#ffefc2"
        : "--c:#0c56d0;--cd:#0a47ad;--t:#0a1f44;--m:#46587a;--b:#d5dff0;--bg:#f5f8fe;--pha:linear-gradient(112deg,#0b74d6,#3560ea 46%,#6f5be0);--nhat:linear-gradient(112deg,#e6f3ff,#efebff);--vien:linear-gradient(112deg,#b5d8fb,#cfc6fa);--l1:#cbe7ff;--l2:#e2daff;--l3:#ffe9dc";

    static string Css(SiteInfo s) => FontFaces(s) + ":root{color-scheme:light;" + Tokens(s) + ";--ease:cubic-bezier(.22,.8,.24,1)}\n" + BaseCss;

    static string FontFaces(SiteInfo s) => string.Concat(new[] { (400, "Regular"), (500, "Medium"), (600, "SemiBold"), (800, "ExtraBold") }
        .Select(f => $"@font-face{{font-family:BVP;font-weight:{f.Item1};font-display:swap;src:url({FontBase(s)}{f.Item2}.woff2) format(\"woff2\")}}\n"));

    const string BaseCss = """
*{box-sizing:border-box}html{scroll-behavior:smooth;scroll-padding-top:92px}
body{margin:0;font:400 17px/1.7 BVP,"Segoe UI",system-ui,-apple-system,Roboto,Arial,sans-serif;color:var(--t);background:#fff;overflow-x:hidden;overflow-x:clip;-webkit-font-smoothing:antialiased}
a{color:var(--c);text-underline-offset:3px;text-decoration-thickness:1px}img{max-width:100%;height:auto}
b,strong{font-weight:600}h1,h2{font-weight:800;letter-spacing:-.025em;text-wrap:balance}h3,h4{font-weight:600;letter-spacing:-.01em}
:focus-visible{outline:3px solid var(--c);outline-offset:3px;border-radius:8px}
.wrap{max-width:1200px;margin:0 auto;padding:0 24px}
.ic{width:1.2em;height:1.2em;flex:none;fill:none;stroke:currentColor;stroke-width:2;stroke-linecap:round;stroke-linejoin:round;vertical-align:-.22em}
header.top{border-bottom:1px solid var(--b);background:rgba(255,255,255,.9);backdrop-filter:saturate(1.4) blur(14px);-webkit-backdrop-filter:saturate(1.4) blur(14px);position:sticky;top:0;z-index:10}
header.top .wrap{display:flex;align-items:center;gap:20px;height:68px}
.logo{display:flex;align-items:center;gap:10px;text-decoration:none;color:var(--t);font-weight:800;font-size:18px;letter-spacing:-.02em}.logo img{height:36px;width:auto}
nav.menu{display:flex;gap:22px;margin-left:auto;align-items:center;flex-wrap:wrap}nav.menu a{text-decoration:none;color:var(--t);font-weight:500;font-size:15px}nav.menu a:hover{color:var(--c)}
.btn{display:inline-flex;align-items:center;justify-content:center;gap:8px;min-height:48px;padding:0 22px;border:1.5px solid transparent;border-radius:999px;background:var(--pha) border-box 0 0/170% 100%;color:#fff!important;font:inherit;font-weight:600;font-size:16px;line-height:1.2;text-decoration:none;text-align:center;cursor:pointer;box-shadow:0 12px 24px -16px rgba(30,60,140,.8);transition:background-position .45s var(--ease),transform .2s var(--ease)}
.btn:hover{background-position:85% 0;transform:translateY(-1px)}.btn:active{transform:none}.btn[disabled]{opacity:.65;cursor:default;transform:none}
.btn.ghost{background:linear-gradient(#fff,#fff) padding-box,var(--vien) border-box;color:var(--t)!important;box-shadow:none}.btn.ghost:hover{background:var(--nhat) padding-box,var(--vien) border-box}
nav.menu .btn{min-height:42px;font-size:15px;padding:0 18px}
.crumb{font-size:14px;color:var(--m);margin:22px 0 6px}.crumb a{color:var(--m);text-decoration:none}.crumb a:hover{color:var(--c)}
.layout{display:grid;grid-template-columns:minmax(0,1fr) 308px;gap:60px;align-items:start}
.meta{color:var(--m);font-size:14.5px;margin-bottom:18px}
.tag{display:inline-block;background:var(--nhat);color:var(--cd);border-radius:20px;padding:3px 12px;font-weight:600;font-size:13.5px;margin-right:8px;text-decoration:none}a.tag:hover{color:var(--c);box-shadow:inset 0 0 0 1.5px var(--c)}
.tag[aria-current]{background:var(--pha);color:#fff}
.lead{font-size:clamp(18px,1.5vw,20px);line-height:1.6;color:var(--m)}
/* Nền trắng pha loang ở đầu trang */
.hero,.lp-hero,.ahero{position:relative;isolation:isolate}
.hero:before,.lp-hero:before,.ahero:before{content:"";position:absolute;z-index:-1;inset:-68px 0 -90px;pointer-events:none;background:radial-gradient(44% 62% at 6% 22%,var(--l1),transparent),radial-gradient(38% 60% at 94% 8%,var(--l2),transparent),radial-gradient(34% 46% at 66% 86%,var(--l3),transparent);-webkit-mask:linear-gradient(#000 45%,transparent);mask:linear-gradient(#000 45%,transparent);opacity:.72}
.hero{padding:40px 0 26px}.hero h1{margin:6px 0 10px;font-size:clamp(30px,4.2vw,50px);line-height:1.14;max-width:21em}.hero p{margin:0;color:var(--m);max-width:760px;font-size:18px}
.cats{display:flex;gap:8px;flex-wrap:wrap;margin-top:20px}.cats .tag{margin:0;padding:6px 14px;font-size:14.5px}
.content h2{font-size:clamp(25px,2.5vw,32px);margin:52px 0 14px;line-height:1.24}.content>h2:first-child{margin-top:0}.content h3{font-size:21px;margin:30px 0 8px;line-height:1.35}.content h4{font-size:18px;margin:22px 0 6px}
.content p{margin:0 0 18px}.content ul,.content ol{margin:0 0 20px;padding-left:24px}.content li{margin:0 0 9px;padding-left:4px}.content li::marker{color:var(--c);font-weight:600}
.content blockquote{margin:26px 0;padding:18px 22px;background:var(--nhat);border-radius:18px}.content blockquote p{margin:0}
.content figure{margin:26px 0}.content figure img{border-radius:16px;border:1px solid var(--b);display:block}.content figcaption{font-size:14.5px;color:var(--m);margin-top:10px}
.table-wrap{overflow-x:auto;margin:22px 0;border:1px solid var(--b);border-radius:18px;background:#fff}table{border-collapse:collapse;width:100%;font-size:15.5px;line-height:1.5}th,td{border:0;border-bottom:1px solid var(--b);padding:12px 16px;text-align:left;vertical-align:top}tr:last-child td{border-bottom:0}th{background:var(--bg);font-weight:600}tbody tr{transition:background .2s}tbody tr:hover{background:var(--bg)}
code{overflow-wrap:anywhere;background:var(--bg);padding:2px 6px;border-radius:6px;font-size:.92em}hr{border:0;border-top:1px solid var(--b);margin:34px 0}
aside .box{border:1px solid var(--b);border-radius:20px;padding:20px;margin-bottom:18px;background:#fff}aside h2{font-size:16px;letter-spacing:-.01em;margin:0 0 12px}
.toc ol{margin:0;padding-left:18px;font-size:15px}.toc li{margin:4px 0}.toc a{text-decoration:none;color:var(--m)}.toc a:hover{color:var(--c)}
.cta{background:var(--nhat);border-radius:28px;padding:36px;margin:48px 0}.cta h2{margin:0 0 8px;font-size:clamp(24px,2.6vw,34px);line-height:1.2}.cta p{color:var(--m);margin:0 0 20px;max-width:40em}.cta .btn{margin:0 8px 8px 0}
.cards{display:grid;grid-template-columns:repeat(auto-fill,minmax(min(300px,100%),1fr));gap:30px 24px;margin:26px 0 44px}
.card{display:flex;flex-direction:column;position:relative}
.card>a{display:block;border-radius:20px;overflow:hidden;background:var(--bg)}.card img{display:block;aspect-ratio:3/2;object-fit:cover;object-position:50% 24%;width:100%;transition:transform .7s var(--ease)}.card:hover img{transform:scale(1.045)}
.card .in{padding:14px 2px 0;display:flex;flex-direction:column;gap:6px;flex:1}
.card h2,.card h3{font-size:19px;font-weight:600;letter-spacing:-.012em;line-height:1.35;margin:0;text-wrap:pretty}.card h2 a,.card h3 a{text-decoration:none;color:var(--t)}.card h2 a:after,.card h3 a:after{content:"";position:absolute;inset:0}.card:hover h2 a,.card:hover h3 a{color:var(--c)}
.card p{margin:0;color:var(--m);font-size:15px;line-height:1.55;display:-webkit-box;-webkit-line-clamp:3;-webkit-box-orient:vertical;overflow:hidden}.card .meta{margin:auto 0 0;padding-top:4px;font-size:13.5px}
.pager{display:flex;gap:8px;justify-content:center;margin:0 0 50px;flex-wrap:wrap}.pager a,.pager span{padding:8px 15px;border:1px solid var(--b);border-radius:999px;text-decoration:none;font-weight:600}.pager span{background:var(--pha);color:#fff;border-color:transparent}
.related{list-style:none;padding:0;margin:0}.related li{margin:0 0 12px;font-size:15px;line-height:1.45}.related a{text-decoration:none;color:var(--t);font-weight:500}.related a:hover{color:var(--c)}
footer{border-top:1px solid var(--b);background:var(--bg);padding:34px 0;margin-top:44px;font-size:14.5px;color:var(--m)}footer .wrap{display:flex;gap:24px;flex-wrap:wrap;justify-content:space-between}footer a{color:var(--m);margin-right:14px;display:inline-block}footer strong{color:var(--t)}
/* Trang tính năng, bảng giá, tài liệu */
.lp-hero{padding:40px 0 30px}.lp-hero .wrap{display:grid;grid-template-columns:minmax(0,1.1fr) minmax(0,1fr);gap:52px;align-items:center}
.lp-hero h1{font-size:clamp(30px,4vw,50px);line-height:1.13;margin:10px 0 16px}.lp-hero p.lead{margin:0 0 24px}
.lp-hero img{border-radius:24px;width:100%;aspect-ratio:1200/630;object-fit:cover;background:var(--bg)}
.lp-actions{display:flex;gap:10px;flex-wrap:wrap}.lp-note{font-size:14.5px;color:var(--m);margin-top:14px}
.lp-sec{padding:10px 0 20px}.lp-sec h2.t{font-size:clamp(25px,2.5vw,32px);line-height:1.24;margin:40px 0 8px}.lp-sec p.s{color:var(--m);margin:0 0 18px}
.faq details,.qa{border:1px solid var(--b);border-radius:18px;margin:0 0 10px;background:#fff;transition:border-color .2s}.faq details[open],.qa[open]{border-color:var(--c)}
.faq summary,.qa summary{cursor:pointer;font-weight:600;font-size:17px;line-height:1.4;padding:17px 52px 17px 20px;list-style:none;position:relative}.faq summary::-webkit-details-marker,.qa summary::-webkit-details-marker{display:none}
.faq summary:before,.faq summary:after,.qa summary:before,.qa summary:after{content:"";position:absolute;right:21px;top:50%;width:14px;height:2px;margin-top:-1px;border-radius:2px;background:var(--c);transition:transform .3s var(--ease)}.faq summary:after,.qa summary:after{transform:rotate(90deg)}.faq [open] summary:after,.qa[open] summary:after{transform:none}
.faq details p{margin:0;padding:0 20px 18px;color:var(--m)}.qa h3{margin:0!important;font-size:17px!important;line-height:1.4!important}.qa>div{padding:0 20px 2px;color:var(--m)}
.plans{display:grid;grid-template-columns:repeat(auto-fill,minmax(min(270px,100%),1fr));gap:20px;margin:28px 0}
.plan{border:1px solid var(--b);border-radius:24px;padding:24px;background:#fff;display:flex;flex-direction:column;gap:10px;position:relative}
.plan.feat{border:2px solid transparent;background:linear-gradient(#fff,#fff) padding-box,var(--pha) border-box}.plan h2{margin:0;font-size:21px}.plan .price{font-size:30px;font-weight:800;letter-spacing:-.03em;color:var(--t)}.plan .price small{font-size:15px;color:var(--m);font-weight:500;letter-spacing:0}
.plan ul{margin:0;padding-left:20px;font-size:15px}.plan li{margin:3px 0}.plan .badge{position:absolute;top:-13px;right:18px;background:var(--pha);color:#fff;border-radius:20px;padding:3px 13px;font-size:13px;font-weight:600}
.plan details{font-size:14px;color:var(--m)}.plan details summary{cursor:pointer;font-weight:600;color:var(--t)}
.res{border:1px solid var(--b);border-radius:24px;padding:24px;background:#fff;display:flex;flex-direction:column;gap:10px}.res h2{font-size:20px;margin:0}.res ul{margin:0;padding-left:20px;font-size:15px;color:var(--m)}.res .lead-form{margin-top:auto}.res .lead-form .row{grid-template-columns:1fr}
.res .ico{width:46px;height:46px;border-radius:14px;background:#e2f6ea;color:#12703c;display:grid;place-items:center;font-weight:800}
.feat-grid{display:grid;grid-template-columns:repeat(auto-fill,minmax(min(300px,100%),1fr));gap:30px 24px;margin:26px 0 44px}
@media(max-width:900px){.layout{grid-template-columns:minmax(0,1fr);gap:0}aside{order:2}body{font-size:16.5px;padding-bottom:78px}.wrap{padding:0 18px}
header.top .wrap{flex-wrap:wrap;height:auto;padding-top:10px;gap:8px}html{scroll-padding-top:116px}
nav.menu{order:3;width:calc(100% + 36px);margin:0 -18px;padding:0 18px 10px;flex-wrap:nowrap;overflow-x:auto;gap:8px;scrollbar-width:none}nav.menu::-webkit-scrollbar{display:none}
nav.menu a{flex:0 0 auto;font-size:14.5px;padding:6px 13px;border:1px solid var(--b);border-radius:999px;background:#fff}nav.menu a.btn{display:none}
.hero,.lp-hero{padding:24px 0 20px}.lp-hero .wrap{grid-template-columns:minmax(0,1fr);gap:24px}.cards,.feat-grid{gap:30px}.cta{padding:24px 20px;border-radius:24px}footer .wrap{flex-direction:column;gap:12px}footer a{margin:4px 14px 4px 0}.content h2{margin-top:42px} }
@media(prefers-reduced-motion:reduce){*,*:before,*:after{animation:none!important;transition:none!important}html{scroll-behavior:auto}}
@view-transition{navigation:auto}
""";

    /// <summary>Kiểu riêng của bài viết và trang tính năng: ảnh mở bài, mục lục bám theo, hình minh họa, hiệu ứng khi cuộn.</summary>
    const string ArticleCss = """

.ahero{padding:26px 0 34px}.ahero .g{display:grid;grid-template-columns:minmax(0,1fr) minmax(0,400px);gap:60px;align-items:center}.ahero .crumb{margin:0 0 18px}
.ahero h1{font-size:clamp(30px,3.7vw,50px);line-height:1.13;margin:0 0 18px}.ahero .lead{margin:0 0 20px;max-width:36em}.ahero .meta{margin:0 0 26px;display:flex;flex-wrap:wrap;gap:6px 14px;align-items:center}.ahero .meta .tag{margin:0}
.art{position:relative;margin:0;border-radius:28px;overflow:hidden;aspect-ratio:5/6;background:var(--bg)}.art img,.art video{position:absolute;inset:0;width:100%;height:100%;object-fit:cover;object-position:50% 28%}.art video{opacity:0;transition:opacity .2s}.art.on video{opacity:1}
.prog{position:fixed;z-index:11;left:0;top:0;height:3px;width:100%;background:var(--pha);transform:scaleX(0);transform-origin:0 0}
/* cột bên phải cao bằng bài thì khối bên trong mới bám theo được khi cuộn */
.art-l{align-items:stretch}.side{position:sticky;top:92px;display:flex;flex-direction:column;gap:18px;max-height:calc(100vh - 112px)}
.muc{position:relative;flex:0 1 auto;min-height:110px;overflow:auto;scrollbar-width:thin}.side .hoi{flex:none}@media(max-height:640px){.side{position:static;max-height:none}}.muc summary{font-weight:600;font-size:16px;list-style:none;margin-bottom:10px}.muc summary::-webkit-details-marker{display:none}
.muc ol{list-style:none;margin:0;padding:0;border-left:2px solid var(--b)}.muc a{display:block;padding:6px 0 6px 16px;margin-left:-2px;border-left:2px solid transparent;color:var(--m);font-size:15px;line-height:1.42;text-decoration:none;transition:color .2s,border-color .2s}.muc a:hover{color:var(--c)}.muc a.on{color:var(--c);border-color:var(--c);font-weight:500}
@media(min-width:901px){.muc summary{pointer-events:none}}
.content .fig{margin:34px 0;border-radius:24px;background:var(--nhat);padding:26px 26px 20px}.fig img{border:0!important;border-radius:12px!important;width:100%;box-shadow:0 22px 44px -28px rgba(16,40,90,.55)}
.fig figcaption{margin:16px 0 0!important;font-size:15px!important;color:var(--t)!important}.fig figcaption a{font-weight:600}
.fig.photo,.fig.phone,.fig.device{display:grid;grid-template-columns:minmax(0,280px) minmax(0,1fr);gap:32px;align-items:center;padding:26px}.fig.phone{grid-template-columns:minmax(0,218px) minmax(0,1fr)}.fig.photo figcaption,.fig.phone figcaption,.fig.device figcaption{margin:0!important;font-size:18px!important;line-height:1.55}.fig.photo figcaption a,.fig.phone figcaption a,.fig.device figcaption a{display:inline-block;margin-top:10px;font-size:16px}
.fig.phone img{border:7px solid #10203a!important;border-radius:30px!important}.fig.device img{box-shadow:none;max-height:320px;object-fit:contain}
/* Để lại số */
.ask{border:1.5px solid transparent;border-radius:24px;background:linear-gradient(#fff,#fff) padding-box,var(--vien) border-box;padding:26px;margin:38px 0;box-shadow:0 26px 50px -40px rgba(16,40,90,.7)}
.ask .h{display:flex;gap:16px;align-items:flex-start;margin:0 0 16px}.ask .h b{display:block;font-weight:800;font-size:22px;letter-spacing:-.02em;line-height:1.25}.ask .h div span{display:block;color:var(--m);font-size:15.5px;line-height:1.5;margin-top:4px}
.ask .xl{flex:none;width:52px;height:60px;border-radius:12px;background:#e2f6ea;color:#12703c;display:grid;place-items:center;font-weight:800;font-size:14px}.ask .av{flex:none;width:60px;height:60px;border-radius:50%;object-fit:cover;object-position:50% 12%;border:0!important}
.lead-form{display:grid;gap:12px;max-width:620px}.lead-form .row{display:grid;grid-template-columns:1fr 1fr;gap:12px}.lead-form .one{display:flex;gap:10px}.lead-form .one input{flex:1;min-width:0}
.lead-form input,.lead-form select,.lead-form textarea{font:inherit;font-size:16px;color:var(--t);height:50px;padding:0 18px;border:1.5px solid var(--b);border-radius:999px;width:100%;background:#fff;transition:border-color .2s,box-shadow .2s}.lead-form textarea{height:auto;padding:13px 18px;border-radius:20px;resize:vertical}
.lead-form input:focus,.lead-form textarea:focus{outline:0;border-color:var(--c);box-shadow:0 0 0 4px color-mix(in srgb,var(--c) 14%,transparent)}.lead-form .bad{border-color:#c62828}.lead-form ::placeholder{color:#6b7a94;opacity:1}
.lead-form .btn{min-height:50px}.lead-form .msg{font-size:15px;line-height:1.5;margin:0}.lead-form .msg:empty{display:none}.lead-form .msg.err{color:#b3261e}.lead-form .note{font-size:13.5px;line-height:1.5;color:var(--m);margin:0}.lead-form .note a{color:var(--m)}
.side .lead-form{gap:10px}.side .box{margin:0;padding:18px 20px}.side .box p{margin:-6px 0 12px;font-size:15px;line-height:1.5;color:var(--m)}.side .lead-form input,.side .lead-form .btn{min-height:46px;height:46px}
.chips{display:flex;flex-wrap:wrap;gap:8px;border:0;margin:0;padding:0}.chips legend{font-weight:600;font-size:15px;padding:0;margin:0 0 8px}.chips label{position:relative;cursor:pointer}.chips input{position:absolute;opacity:0;width:1px;height:1px;padding:0}.chips span{display:block;padding:8px 15px;border:1.5px solid var(--b);border-radius:999px;font-size:15px;line-height:1.35;font-weight:500;background:#fff;transition:background .2s,border-color .2s}.chips label:hover span{border-color:var(--c)}.chips input:checked+span{background:var(--nhat);border-color:var(--c);color:var(--cd)}.chips input:focus-visible+span{outline:3px solid var(--c);outline-offset:2px}
.hp{position:absolute!important;left:-9999px!important;width:1px;height:1px;overflow:hidden}
.done{display:grid;gap:14px;justify-items:start}.done .ok{display:flex;gap:12px;align-items:center;font-weight:600;font-size:18px;line-height:1.35}.done svg{flex:none;width:44px;height:44px;border-radius:50%;background:#dff5e8;stroke:#0b7a43;stroke-width:3;fill:none;stroke-linecap:round;stroke-linejoin:round}.done path{stroke-dasharray:30;stroke-dashoffset:30;animation:ve .5s .15s var(--ease) forwards}@keyframes ve{to{stroke-dashoffset:0}}.done p{margin:0;color:var(--m);font-size:15.5px}
.panel{display:grid;grid-template-columns:minmax(0,1fr) 300px;gap:40px;background:var(--nhat);border-radius:32px;margin:56px 0;overflow:hidden}.panel .l{padding:42px 0 42px 42px}.panel h2{margin:0 0 8px;font-size:clamp(27px,3vw,40px);line-height:1.15}.panel .l>p{margin:0 0 22px;color:var(--m);max-width:34em}.panel .r{position:relative;min-height:320px}.panel .r img{position:absolute;inset:0;width:100%;height:100%;object-fit:cover;object-position:50% 20%}
.panel .alt{margin:18px 0 0;font-size:15.5px;color:var(--m)}.panel .alt a{font-weight:600;white-space:nowrap}
dialog.goi{border:0;border-radius:28px;padding:0;width:min(460px,calc(100vw - 28px));color:var(--t);box-shadow:0 40px 90px -30px rgba(10,30,70,.6)}dialog.goi::backdrop{background:rgba(12,28,58,.42)}dialog.goi[open]{animation:len .32s var(--ease)}@keyframes len{from{transform:translateY(26px);opacity:0}}
.goi .in{padding:28px}.goi h2{margin:0 44px 6px 0;font-size:25px;line-height:1.2}.goi .in>p{margin:0 0 18px;color:var(--m);font-size:15.5px}.goi .x{position:absolute;right:16px;top:16px;width:42px;height:42px;border:0;border-radius:50%;background:var(--bg);color:var(--t);cursor:pointer;display:grid;place-items:center}
.tn{display:grid;grid-template-columns:repeat(auto-fit,minmax(min(260px,100%),1fr));gap:14px;margin:22px 0 0}.tn a{display:flex;gap:14px;justify-content:space-between;align-items:center;border:1.5px solid transparent;border-radius:20px;padding:18px 20px;background:linear-gradient(#fff,#fff) padding-box,var(--vien) border-box;color:var(--t);font-weight:600;line-height:1.35;text-decoration:none;transition:transform .25s var(--ease)}.tn a:hover{background:var(--nhat) padding-box,var(--vien) border-box;transform:translateY(-2px)}.tn .ic{color:var(--c);transition:transform .25s var(--ease)}.tn a:hover .ic{transform:translateX(4px)}
.more h2{font-size:clamp(25px,2.6vw,34px);line-height:1.2;margin:56px 0 0}
/* Hiện dần khi cuộn tới: chỉ khi JS đã gắn lớp «fx», không có JS thì mọi thứ hiện sẵn */
.fx .rv{opacity:0;transform:translateY(22px);transition:opacity .7s var(--ease),transform .7s var(--ease)}.fx .rv.in{opacity:1;transform:none}
@media(max-width:900px){.ahero{padding:18px 0 22px}.ahero .g{grid-template-columns:minmax(0,1fr);gap:22px}.ahero .crumb{margin-bottom:12px}.ahero .lp-actions .btn{padding:0 15px;font-size:15.5px}.art{aspect-ratio:4/3;border-radius:24px}.art img,.art video{object-position:50% 22%}
.side{position:static;max-height:none;display:block;margin:0 0 26px}.side .muc{overflow:visible;min-height:0}.side .hoi{display:none}.side .muc{padding:0 18px;border-radius:18px;margin:0}.side .muc summary{margin:0;padding:15px 30px 15px 0;cursor:pointer;position:relative}.side .muc summary:after{content:"";position:absolute;right:4px;top:19px;width:9px;height:9px;border:solid var(--c);border-width:0 2px 2px 0;transform:rotate(45deg);transition:transform .3s}.side .muc[open] summary:after{transform:rotate(-135deg);top:24px}.muc ol{margin:0 0 16px}
.art-l aside{order:-1}
.content .fig{padding:16px 16px 18px;margin:28px 0}.fig.photo,.fig.phone,.fig.device{grid-template-columns:minmax(0,1fr);gap:18px;justify-items:center;padding:22px 20px}.fig.phone img{max-width:216px;margin:auto;display:block}.fig.photo img{max-height:340px;object-fit:cover}.fig.photo figcaption,.fig.phone figcaption,.fig.device figcaption{font-size:16px!important;justify-self:start}
.ask{padding:20px 18px;margin:32px 0}.ask .h b{font-size:20px}.lead-form .row{grid-template-columns:1fr}.panel{grid-template-columns:minmax(0,1fr);gap:0;border-radius:26px;margin:44px 0}.panel .l{padding:28px 20px 24px}.panel .r{display:none}
dialog.goi{margin:auto auto 0;width:100%;max-width:none;border-radius:28px 28px 0 0}.goi .in{padding:26px 20px calc(26px + env(safe-area-inset-bottom))} }
@media(min-width:600px) and (max-width:900px){.art{aspect-ratio:2/1}}
@media(max-width:480px){.ask .lead-form .one,.goi .lead-form .one,.panel .lead-form .one{flex-direction:column}.lead-form .one input{flex:none}.lead-form .one .btn{width:100%}.chips span{padding:7px 13px;font-size:14.5px}}
/* ---- Liên hệ nhanh: máy tính là cột nút nổi bên phải, máy tính bảng và điện thoại là thanh dưới. Khối này giống hệt ở hai trang chủ và SeoPages.Style.cs ---- */
.lh{--k:var(--ink,var(--t));--n:var(--line,var(--b));position:fixed;z-index:40;right:14px;bottom:22px;display:grid;gap:11px}
.lh>.k{position:relative;display:block;color:var(--k);text-decoration:none;animation:lh-vao .5s var(--ease) both}.lh>.k:nth-child(2){animation-delay:.06s}.lh>.k:nth-child(3){animation-delay:.12s}.lh>.k:nth-child(4){animation-delay:.18s}@keyframes lh-vao{from{opacity:0;transform:translateX(26px)}}
.lh i{position:relative;display:grid;place-items:center;width:52px;height:52px;border-radius:50%;color:#fff;font:800 14.5px/1 BVP,"Segoe UI",sans-serif;letter-spacing:-.03em;box-shadow:inset 0 1px 0 rgba(255,255,255,.35),0 12px 22px -12px rgba(10,31,68,.75);transition:transform .25s var(--ease)}.lh i .ic{width:23px;height:23px}.lh .k:hover i{transform:scale(1.09)}.lh .k:active i{transform:scale(.96)}
.lh .g i{background:linear-gradient(140deg,#17ab63,#0a7f52)}.lh .z i{background:linear-gradient(140deg,#2b86ff,#0062f0)}.lh .n i{background:linear-gradient(140deg,#8a69ee,#5a3fd3)}.lh .e i{background:linear-gradient(140deg,#ec7134,#cf4a12)}
.lh .g i::after{content:"";position:absolute;inset:0;border-radius:50%;border:2px solid #17ab63;animation:lh-song 2.8s ease-out infinite}@keyframes lh-song{from{opacity:.8}65%,to{opacity:0;transform:scale(1.5)}}
.lh .k span{position:absolute;right:calc(100% + 10px);top:50%;padding:9px 16px;border-radius:999px;background:#fff;font-weight:600;font-size:15px;line-height:1.35;white-space:nowrap;box-shadow:0 0 0 1px var(--n),0 14px 26px -16px rgba(10,31,68,.6);opacity:0;visibility:hidden;transform:translate(8px,-50%);transition:opacity .2s,transform .25s var(--ease),visibility .2s}.lh em{font-style:normal;font-weight:400}
.lh .k:hover span,.lh .k:focus-visible span{opacity:1;visibility:visible;transform:translate(0,-50%)}.lh .k:focus-visible{outline-offset:3px;border-radius:50%}
.lh>.btn{display:none}
@media(max-width:900px){.lh{inset:auto 0 0;grid-template-columns:repeat(4,1fr) minmax(96px,1.75fr);gap:2px;align-items:center;padding:8px 10px calc(8px + env(safe-area-inset-bottom,0px));background:#fff;box-shadow:0 -1px 0 var(--n)}
.lh>.k{display:grid;justify-items:center;gap:4px;animation:none}.lh i{width:34px;height:34px;font-size:10.5px;box-shadow:none}.lh i .ic{width:17px;height:17px}.lh .k span,.lh .k:hover span,.lh .k:focus-visible span{position:static;padding:0;background:none;box-shadow:none;opacity:1;visibility:visible;transform:none;font-size:12.5px;line-height:1.25}.lh em{display:none}.lh .k:focus-visible{border-radius:12px;outline-offset:0}
.lh>.btn{display:inline-flex;min-height:50px;padding:0 10px;margin-left:6px;font-size:15.5px;border-radius:16px;white-space:nowrap}.lh>.btn:hover{transform:none} }
@media print{.lh{display:none} }
/* Màn vừa: chừa chỗ cho cột nút nổi để không đè lên cột bên phải của trang */
@media(min-width:901px){.wrap{padding-right:max(24px,78px - max(0px,(100vw - 1200px)/2))} }
@media print{header.top,.prog,.side,.ask,.panel,.lp-actions{display:none!important}.fx .rv{opacity:1;transform:none}}
""";
}
