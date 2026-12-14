package vn.sana.sbox.sbox_pos

import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.LinearGradient
import android.graphics.Paint
import android.graphics.RectF
import android.graphics.Shader
import android.graphics.Typeface
import android.text.TextPaint
import android.text.TextUtils
import android.util.Base64
import org.json.JSONArray
import org.json.JSONObject
import java.text.NumberFormat
import java.util.Locale

/**
 * Vẽ màn khách (máy Android 6: Sunmi T1 DSKernel, Presentation gọn) thành một ảnh — cùng bố cục với màn Flutter:
 * máy thu ngân quyết định giai đoạn (`phase`), ở đây chỉ vẽ.
 * - table: lời chào + tên bàn, số khách
 * - order: lời chào cửa hàng | hóa đơn
 * - checkout: số tiền cần trả, khách đưa, tiền thối | hóa đơn
 * - qr: mã QR (ảnh PNG do Dart vẽ từ chuỗi VietQR — `qrPngB64`) đúng số tiền của mã | hóa đơn
 * - underpaid: chuyển thiếu | hóa đơn
 * - paid: «Thanh toán thành công» toàn màn; [thanks] = lời cảm ơn
 * Nền trắng + xanh thương hiệu (#147A7C). Màn ngang chia trái | phải, màn dọc trên | dưới.
 */
object CustomerDisplayCanvas {
    private val INK = Color.parseColor("#0F172A")
    private val MUTED = Color.parseColor("#64748B")
    private val SLATE600 = Color.parseColor("#475569")
    private val SLATE400 = Color.parseColor("#94A3B8")
    private val LINE = Color.parseColor("#E2E8F0")
    private val BRAND50 = Color.parseColor("#EDFAFA")
    private val BRAND100 = Color.parseColor("#CFEFEF")
    private val BRAND600 = Color.parseColor("#147A7C")
    private val BRAND700 = Color.parseColor("#106668")
    private val BRAND800 = Color.parseColor("#0E5658")
    private val WARN = Color.parseColor("#D97706")
    private val WARN_SOFT = Color.parseColor("#FEF3C7")
    private val WARN_TEXT = Color.parseColor("#92400E")
    private val DANGER = Color.parseColor("#DC2626")

    private val money = NumberFormat.getInstance(Locale("vi", "VN"))

    /** Giai đoạn; POS bản cũ không gửi `phase` → suy ra như màn Flutter. */
    fun phaseOf(j: JSONObject): String {
        val p = j.optString("phase", "").trim().lowercase(Locale.US)
        if (p.isNotEmpty()) return p
        if (j.optString("paymentStatus", "").equals("confirmed", ignoreCase = true)) return "paid"
        if (j.optString("paymentQrUrl", "").isNotBlank()) return "qr"
        if (j.optString("mode", "idle") != "active") return "idle"
        val lines = j.optJSONArray("lines")
        if (lines == null || lines.length() == 0) {
            return if (j.optString("tableLabel", "").isNotBlank()) "table" else "idle"
        }
        return "order"
    }

    fun qrBitmap(j: JSONObject): Bitmap? {
        val b64 = j.optString("qrPngB64", "").trim()
        if (b64.isEmpty()) return null
        return try {
            val bytes = Base64.decode(b64, Base64.DEFAULT)
            BitmapFactory.decodeByteArray(bytes, 0, bytes.size)
        } catch (_: Throwable) {
            null
        }
    }

    /** [qrFallback]: ảnh QR tải từ `paymentQrUrl` khi POS bản cũ không gửi ảnh. */
    fun render(j: JSONObject, w: Int, h: Int, thanks: Boolean = false, qrFallback: Bitmap? = null): Bitmap {
        val bmp = Bitmap.createBitmap(w, h, Bitmap.Config.ARGB_8888)
        val c = Canvas(bmp)
        c.drawColor(Color.WHITE)
        val s = (minOf(w, h) / 600f).coerceIn(0.8f, 2.0f)
        val full = RectF(0f, 0f, w.toFloat(), h.toFloat())
        when (val phase = phaseOf(j)) {
            "paid" -> if (thanks) drawThanks(c, full, j, s) else drawPaid(c, full, j, s)
            "table" -> drawTable(c, full, j, s)
            else -> {
                val landscape = w >= h * 1.1f
                val payFocus = phase == "qr" || phase == "checkout" || phase == "underpaid"
                val hero: RectF
                val side: RectF
                if (landscape) {
                    val billW = (w * 0.42f).coerceIn(340f * s, maxOf(340f * s, w * 0.55f)).coerceAtMost(w * 0.6f)
                    hero = RectF(0f, 0f, w - billW, h.toFloat())
                    side = RectF(w - billW, 0f, w.toFloat(), h.toFloat())
                } else {
                    val heroH = if (payFocus) h * 0.56f else minOf(w * 9f / 16f, h * 0.42f)
                    hero = RectF(0f, 0f, w.toFloat(), heroH)
                    side = RectF(0f, heroH, w.toFloat(), h.toFloat())
                }
                when (phase) {
                    "qr" -> drawQrPanel(c, hero, j, s, qrBitmap(j) ?: qrFallback)
                    "checkout" -> drawCheckout(c, hero, j, s)
                    "underpaid" -> drawUnderpaid(c, hero, j, s)
                    else -> drawWelcome(c, hero, j, s)
                }
                val sep = Paint().apply { color = LINE; strokeWidth = 1f }
                if (landscape) c.drawLine(side.left, 0f, side.left, h.toFloat(), sep)
                else c.drawLine(0f, side.top, w.toFloat(), side.top, sep)
                drawBill(c, side, j, s)
            }
        }
        return bmp
    }

    // ───────────────────────── Khung chung ─────────────────────────

    private fun paint(size: Float, color: Int, bold: Boolean = false, align: Paint.Align = Paint.Align.LEFT) =
        TextPaint(Paint.ANTI_ALIAS_FLAG).apply {
            textSize = size
            this.color = color
            typeface = if (bold) Typeface.DEFAULT_BOLD else Typeface.DEFAULT
            textAlign = align
        }

    private fun fmt(v: Double): String = "${money.format(Math.round(v))} đ"

    private fun ellipsize(text: String, p: TextPaint, maxW: Float): String =
        TextUtils.ellipsize(text, p, maxW.coerceAtLeast(1f), TextUtils.TruncateAt.END).toString()

    /** Chữ một dòng, tự thu nhỏ cho vừa [maxW]; trả chiều cao dòng. */
    private fun fitText(c: Canvas, text: String, p: TextPaint, x: Float, baseline: Float, maxW: Float): Float {
        val wNow = p.measureText(text)
        if (wNow > maxW && wNow > 0) p.textSize = p.textSize * (maxW / wNow)
        c.drawText(text, x, baseline, p)
        return p.textSize
    }

    private fun storeName(j: JSONObject) = j.optString("storeName", "").trim()

    /** Nền chéo: màu nhạt → trắng → màu nhạt. */
    private fun drawGradient(c: Canvas, r: RectF, tint: Int) {
        val g = Paint().apply {
            shader = LinearGradient(r.left, r.top, r.right, r.bottom, intArrayOf(tint, Color.WHITE, tint), null, Shader.TileMode.CLAMP)
        }
        c.drawRect(r, g)
    }

    /** Logo: vòng tròn chữ cái đầu tên cửa hàng (màn gọn không tải logo). */
    private fun drawLogo(c: Canvas, cx: Float, cy: Float, size: Float, store: String) {
        val r = size / 2f
        c.drawCircle(cx, cy, r, Paint(Paint.ANTI_ALIAS_FLAG).apply { color = Color.WHITE })
        c.drawCircle(cx, cy, r - size * 0.015f, Paint(Paint.ANTI_ALIAS_FLAG).apply {
            color = BRAND100; style = Paint.Style.STROKE; strokeWidth = maxOf(1.5f, size * 0.03f)
        })
        val letter = store.trim().firstOrNull()?.uppercaseChar()?.toString() ?: "S"
        val p = paint(size * 0.46f, BRAND600, bold = true, align = Paint.Align.CENTER)
        c.drawText(letter, cx, cy - (p.descent() + p.ascent()) / 2f, p)
    }

    /** Các dòng chữ căn giữa theo chiều dọc trong [r]. */
    private class Row(val text: String, val p: TextPaint, val gapAfter: Float = 0f)

    private fun drawCenteredRows(c: Canvas, r: RectF, rows: List<Row>, topBlock: Float = 0f, drawTop: ((Float) -> Unit)? = null) {
        val maxW = r.width() * 0.9f
        for (row in rows) {
            val wNow = row.p.measureText(row.text)
            if (wNow > maxW && wNow > 0) row.p.textSize *= maxW / wNow
        }
        val total = topBlock + rows.sumOf { (it.p.textSize * 1.25f + it.gapAfter).toDouble() }.toFloat()
        var y = r.top + (r.height() - total) / 2f
        drawTop?.invoke(y)
        y += topBlock
        val cx = r.centerX()
        for (row in rows) {
            val lineH = row.p.textSize * 1.25f
            row.p.textAlign = Paint.Align.CENTER
            c.drawText(row.text, cx, y + lineH * 0.8f, row.p)
            y += lineH + row.gapAfter
        }
    }

    // ───────────────────────── Chào / bàn ─────────────────────────

    private fun drawWelcome(c: Canvas, r: RectF, j: JSONObject, s: Float) {
        drawGradient(c, r, BRAND50)
        val store = storeName(j)
        val logo = 112f * s
        val rows = mutableListOf(
            Row(if (store.isNotEmpty()) store else "Xin chào quý khách", paint(30f * s, INK, bold = true), 8f * s),
        )
        if (store.isNotEmpty()) rows.add(Row("Xin chào quý khách", paint(18f * s, BRAND600, bold = true)))
        drawCenteredRows(c, r, rows, topBlock = logo + 20f * s) { top ->
            drawLogo(c, r.centerX(), top + logo / 2f, logo, store)
        }
    }

    private fun drawTable(c: Canvas, r: RectF, j: JSONObject, s: Float) {
        drawGradient(c, r, BRAND50)
        val store = storeName(j)
        val table = j.optString("tableLabel", "").trim()
        val guests = j.optInt("guestCount", 0)
        val logo = 96f * s
        val rows = mutableListOf(Row("Chào mừng quý khách", paint(34f * s, INK, bold = true), 6f * s))
        if (store.isNotEmpty()) rows.add(Row(store, paint(18f * s, MUTED), 18f * s))
        if (table.isNotEmpty()) rows.add(Row(table, paint(32f * s, BRAND700, bold = true), 10f * s))
        if (guests > 0) rows.add(Row("$guests khách", paint(20f * s, SLATE600, bold = true), 12f * s))
        rows.add(Row("Mời quý khách chọn món", paint(18f * s, MUTED)))
        drawCenteredRows(c, r, rows, topBlock = logo + 20f * s) { top ->
            drawLogo(c, r.centerX(), top + logo / 2f, logo, store)
        }
    }

    // ───────────────────────── Hóa đơn ─────────────────────────

    private class BillLine(
        val name: String,
        val qty: Double,
        val unitPrice: Double,
        val listUnitPrice: Double?,
        val lineTotal: Double,
        val unit: String,
        val note: String,
    )

    private fun lines(j: JSONObject): List<BillLine> {
        val arr = j.optJSONArray("lines") ?: JSONArray()
        val out = mutableListOf<BillLine>()
        for (i in 0 until arr.length()) {
            val o = arr.optJSONObject(i) ?: continue
            val list = if (o.has("listUnitPrice")) o.optDouble("listUnitPrice", 0.0) else null
            out.add(
                BillLine(
                    name = o.optString("name", "").trim().ifBlank { "Món" },
                    qty = o.optDouble("qty", 0.0),
                    unitPrice = o.optDouble("unitPrice", 0.0),
                    listUnitPrice = list,
                    lineTotal = o.optDouble("lineTotal", 0.0),
                    unit = o.optString("unitLabel", "").trim(),
                    note = o.optString("note", "").split('\n').map { it.trim() }.filter { it.isNotEmpty() }.joinToString(" · "),
                ),
            )
        }
        return out
    }

    private fun qtyText(q: Double): String =
        if (q == Math.floor(q)) q.toLong().toString() else String.format(Locale.US, "%.2f", q).trimEnd('0').trimEnd('.')

    private fun drawBill(c: Canvas, r: RectF, j: JSONObject, s: Float) {
        val pad = 14f + 8f * s
        val left = r.left + pad
        val right = r.right - pad
        val w = right - left
        var y = r.top + pad * 0.9f
        val all = lines(j)
        val store = storeName(j)
        val table = j.optString("tableLabel", "").trim()
        val title = if (table.isEmpty() || table == "Đơn hiện tại") "Đơn hàng" else table
        val orderNo = j.optString("orderNo", "").trim()
        val guests = j.optInt("guestCount", 0)
        val sub = listOfNotNull(orderNo.ifEmpty { null }, if (guests > 0) "$guests khách" else null).joinToString(" · ")

        // Đầu hóa đơn: logo · tên bàn / mã đơn · huy hiệu số món.
        val logo = 40f * s
        drawLogo(c, left + logo / 2f, y + logo / 2f, logo, store)
        val itemCount = Math.round(all.sumOf { it.qty }).toInt()
        val badgeP = paint(13f * s, BRAND700, bold = true)
        val badgeText = "$itemCount món"
        val badgeW = if (all.isEmpty()) 0f else badgeP.measureText(badgeText) + 20f * s
        if (badgeW > 0) {
            val br = RectF(right - badgeW, y + logo / 2f - 12f * s, right, y + logo / 2f + 12f * s)
            c.drawRoundRect(br, 12f * s, 12f * s, Paint(Paint.ANTI_ALIAS_FLAG).apply { color = BRAND50 })
            badgeP.textAlign = Paint.Align.CENTER
            c.drawText(badgeText, br.centerX(), br.centerY() + badgeP.textSize * 0.35f, badgeP)
        }
        val tx = left + logo + 10f * s
        val tw = right - badgeW - 8f * s - tx
        val titleP = paint(19f * s, INK, bold = true)
        c.drawText(ellipsize(title, titleP, tw), tx, y + logo * 0.45f, titleP)
        val subP = paint(13.5f * s, MUTED)
        c.drawText(ellipsize(sub.ifEmpty { store }, subP, tw), tx, y + logo * 0.92f, subP)
        y += logo + 10f * s
        val rule = Paint().apply { color = LINE; strokeWidth = 1f }
        c.drawLine(left, y, right, y, rule)

        // Chân: các dòng tiền cộng được.
        val subtotal = j.optDouble("subtotal", 0.0)
        val lineDiscount = j.optDouble("lineDiscount", 0.0)
        val discount = j.optDouble("discount", 0.0)
        val fee = j.optDouble("feeAmount", 0.0)
        val vat = j.optDouble("vatAmount", 0.0)
        val total = j.optDouble("total", 0.0)
        val adj = mutableListOf<Triple<String, String, Int>>()
        if (lineDiscount > 0.5 || discount > 0.5 || Math.abs(fee) > 0.5 || vat > 0.5) {
            adj.add(Triple("Tạm tính", fmt(subtotal), INK))
            if (lineDiscount > 0.5) adj.add(Triple("Khuyến mãi", "-${fmt(lineDiscount)}", DANGER))
            if (discount > 0.5) adj.add(Triple("Giảm giá", "-${fmt(discount)}", DANGER))
            if (Math.abs(fee) > 0.5) adj.add(Triple("Phụ phí / phí giao", fmt(fee), INK))
            if (vat > 0.5) adj.add(Triple("Thuế VAT", fmt(vat), INK))
        }
        val adjRowH = 22f * s
        val totalH = 44f * s
        val footerH = 8f * s + adj.size * adjRowH + (if (adj.isEmpty()) 0f else 4f * s) + totalH
        val listTop = y + 6f * s
        val listBottom = r.bottom - pad * 0.8f - footerH - 6f * s

        // Danh sách: món mới nhất ở cuối — không đủ chỗ thì giữ các món cuối, báo số món phía trên.
        val nameP = paint(16.5f * s, INK, bold = true)
        val priceP = paint(13f * s, MUTED)
        val noteP = paint(12.5f * s, SLATE600).apply { textSkewX = -0.2f }
        val totalP = paint(16.5f * s, INK, bold = true, align = Paint.Align.RIGHT)
        fun rowH(l: BillLine) = (nameP.textSize * 1.3f + priceP.textSize * 1.3f + (if (l.note.isNotEmpty()) noteP.textSize * 1.3f else 0f) + 8f * s)
        if (all.isEmpty()) {
            val p = paint(18f * s, MUTED, align = Paint.Align.CENTER)
            c.drawText("Chưa có món", (left + right) / 2f, (listTop + listBottom) / 2f, p)
        } else {
            val moreP = paint(12.5f * s, MUTED)
            var avail = listBottom - listTop
            var start = all.size
            while (start > 0 && avail - rowH(all[start - 1]) >= (if (start - 1 > 0) moreP.textSize * 1.6f else 0f)) {
                avail -= rowH(all[start - 1])
                start--
            }
            if (start == all.size) start = all.size - 1
            var ly = listTop
            if (start > 0) {
                c.drawText("… $start món phía trên", left, ly + moreP.textSize * 1.2f, moreP)
                ly += moreP.textSize * 1.6f
            }
            for (i in start until all.size) {
                val l = all[i]
                val qty = "${qtyText(l.qty)}×"
                val qp = paint(15f * s, BRAND700, bold = true, align = Paint.Align.CENTER)
                val qw = maxOf(34f * s, qp.measureText(qty) + 12f * s)
                val qr = RectF(left, ly + 2f * s, left + qw, ly + 2f * s + qp.textSize * 1.45f)
                c.drawRoundRect(qr, 6f * s, 6f * s, Paint(Paint.ANTI_ALIAS_FLAG).apply { color = BRAND50 })
                c.drawText(qty, qr.centerX(), qr.centerY() + qp.textSize * 0.36f, qp)
                val totText = fmt(l.lineTotal)
                val totW = totalP.measureText(totText)
                val nx = left + qw + 10f * s
                val nw = right - totW - 8f * s - nx
                val nb = ly + nameP.textSize * 1.05f
                c.drawText(ellipsize(l.name, nameP, nw), nx, nb, nameP)
                c.drawText(totText, right, nb, totalP)
                var py = nb + priceP.textSize * 1.3f
                var px = nx
                if (l.listUnitPrice != null && l.listUnitPrice > l.unitPrice + 0.5) {
                    val strike = paint(13f * s, SLATE400).apply { isStrikeThruText = true }
                    val t = "${money.format(Math.round(l.listUnitPrice))} "
                    c.drawText(t, px, py, strike)
                    px += strike.measureText(t)
                    priceP.color = DANGER
                } else {
                    priceP.color = MUTED
                }
                c.drawText(ellipsize(fmt(l.unitPrice) + if (l.unit.isNotEmpty()) " / ${l.unit}" else "", priceP, right - px), px, py, priceP)
                if (l.note.isNotEmpty()) {
                    py += noteP.textSize * 1.3f
                    c.drawText(ellipsize(l.note, noteP, right - nx), nx, py, noteP)
                }
                ly += rowH(l)
            }
        }

        // Chân hóa đơn.
        var fy = r.bottom - pad * 0.8f - footerH
        c.drawLine(left, fy, right, fy, rule)
        fy += 8f * s
        val labP = paint(15f * s, SLATE600)
        for ((lab, value, color) in adj) {
            val vp = paint(16f * s, color, bold = true, align = Paint.Align.RIGHT)
            c.drawText(lab, left, fy + adjRowH * 0.75f, labP)
            c.drawText(value, right, fy + adjRowH * 0.75f, vp)
            fy += adjRowH
        }
        if (adj.isNotEmpty()) fy += 4f * s
        val tl = paint(17f * s, INK, bold = true)
        c.drawText("TỔNG CỘNG", left, fy + totalH * 0.68f, tl)
        val tv = paint(32f * s, BRAND700, bold = true, align = Paint.Align.RIGHT)
        val maxTv = w - tl.measureText("TỔNG CỘNG") - 12f * s
        val tText = fmt(total)
        if (tv.measureText(tText) > maxTv) tv.textSize *= maxTv / tv.measureText(tText)
        c.drawText(tText, right, fy + totalH * 0.72f, tv)
    }

    // ───────────────────────── Thanh toán ─────────────────────────

    private fun due(j: JSONObject): Double =
        if (j.has("dueAmount")) j.optDouble("dueAmount", 0.0) else j.optDouble("total", 0.0)

    private fun payments(j: JSONObject): List<Pair<String, Double>> {
        val out = mutableListOf<Pair<String, Double>>()
        val dep = j.optDouble("depositAmount", 0.0)
        if (dep > 0.5) out.add("Đã đặt cọc" to dep)
        val arr = j.optJSONArray("payments") ?: return out
        for (i in 0 until arr.length()) {
            val o = arr.optJSONObject(i) ?: continue
            val a = o.optDouble("amount", 0.0)
            if (a > 0.5) out.add(o.optString("label", "").ifBlank { "Thanh toán" } to a)
        }
        return out
    }

    /** Thẻ trắng các dòng thanh toán (+ tiền thối) căn giữa ngang, đỉnh tại [top]; trả chiều cao. */
    private fun drawPaymentsCard(c: Canvas, r: RectF, top: Float, j: JSONObject, s: Float, includeChange: Boolean = true): Float {
        val rows = payments(j)
        val change = if (includeChange) j.optDouble("changeAmount", 0.0) else 0.0
        if (rows.isEmpty() && change <= 0.5) return 0f
        val rowH = 24f * s
        val changeH = if (change > 0.5) 40f * s else 0f
        val h = 20f * s + rows.size * rowH + changeH + (if (rows.isNotEmpty() && changeH > 0) 10f * s else 0f)
        val cw = minOf(460f * s, r.width() * 0.88f)
        val card = RectF(r.centerX() - cw / 2f, top, r.centerX() + cw / 2f, top + h)
        c.drawRoundRect(card, 14f * s, 14f * s, Paint(Paint.ANTI_ALIAS_FLAG).apply { color = Color.WHITE })
        c.drawRoundRect(card, 14f * s, 14f * s, Paint(Paint.ANTI_ALIAS_FLAG).apply { color = LINE; style = Paint.Style.STROKE; strokeWidth = 1f })
        var y = top + 10f * s
        val lp = paint(16f * s, SLATE600)
        val vp = paint(17f * s, INK, bold = true, align = Paint.Align.RIGHT)
        for ((lab, v) in rows) {
            c.drawText(ellipsize(lab, lp, cw * 0.5f), card.left + 16f * s, y + rowH * 0.75f, lp)
            c.drawText(fmt(v), card.right - 16f * s, y + rowH * 0.75f, vp)
            y += rowH
        }
        if (change > 0.5) {
            if (rows.isNotEmpty()) {
                c.drawLine(card.left + 16f * s, y + 5f * s, card.right - 16f * s, y + 5f * s, Paint().apply { color = LINE })
                y += 10f * s
            }
            val cl = paint(19f * s, BRAND700, bold = true)
            val cv = paint(30f * s, BRAND700, bold = true, align = Paint.Align.RIGHT)
            c.drawText("Tiền thối lại", card.left + 16f * s, y + changeH * 0.7f, cl)
            c.drawText(fmt(change), card.right - 16f * s, y + changeH * 0.75f, cv)
        }
        return h
    }

    private fun drawCheckout(c: Canvas, r: RectF, j: JSONObject, s: Float) {
        c.drawRect(r, Paint().apply { color = BRAND50 })
        val label = paint(17f * s, SLATE600, bold = true, align = Paint.Align.CENTER)
        val amount = paint(52f * s, BRAND800, bold = true, align = Paint.Align.CENTER)
        val amountText = fmt(due(j))
        val maxW = r.width() * 0.9f
        if (amount.measureText(amountText) > maxW) amount.textSize *= maxW / amount.measureText(amountText)
        val cardH = estimatePaymentsH(j, s)
        val blockH = 22f * s + amount.textSize * 1.2f + (if (cardH > 0) 14f * s + cardH else 0f)
        var y = r.top + (r.height() - blockH) / 2f
        c.drawText("Số tiền cần thanh toán", r.centerX(), y + 17f * s, label)
        y += 22f * s
        c.drawText(amountText, r.centerX(), y + amount.textSize, amount)
        y += amount.textSize * 1.2f + 14f * s
        drawPaymentsCard(c, r, y, j, s)
    }

    private fun estimatePaymentsH(j: JSONObject, s: Float): Float {
        val rows = payments(j).size
        val change = j.optDouble("changeAmount", 0.0) > 0.5
        if (rows == 0 && !change) return 0f
        return 20f * s + rows * 24f * s + (if (change) 40f * s else 0f) + (if (rows > 0 && change) 10f * s else 0f)
    }

    private fun drawUnderpaid(c: Canvas, r: RectF, j: JSONObject, s: Float) {
        c.drawRect(r, Paint().apply { color = WARN_SOFT })
        val need = if (j.has("qrAmount")) j.optDouble("qrAmount", 0.0) else due(j)
        val got = j.optDouble("receivedAmount", 0.0)
        val missing = maxOf(0.0, need - got)
        val icon = 56f * s
        val title = paint(28f * s, WARN_TEXT, bold = true, align = Paint.Align.CENTER)
        val cardH = 3 * 26f * s + 34f * s
        val note = paint(16f * s, WARN_TEXT, align = Paint.Align.CENTER)
        val blockH = icon + 10f * s + title.textSize * 1.3f + 16f * s + cardH + 14f * s + note.textSize * 1.3f
        var y = r.top + (r.height() - blockH) / 2f
        val ic = Paint(Paint.ANTI_ALIAS_FLAG).apply { color = WARN; style = Paint.Style.STROKE; strokeWidth = 5f * s }
        c.drawCircle(r.centerX(), y + icon / 2f, icon / 2f - 3f * s, ic)
        val ex = paint(icon * 0.6f, WARN, bold = true, align = Paint.Align.CENTER)
        c.drawText("!", r.centerX(), y + icon / 2f + ex.textSize * 0.36f, ex)
        y += icon + 10f * s
        fitText(c, "Chuyển khoản chưa đủ", title, r.centerX(), y + title.textSize, r.width() * 0.9f)
        y += title.textSize * 1.3f + 16f * s
        val cw = minOf(460f * s, r.width() * 0.88f)
        val card = RectF(r.centerX() - cw / 2f, y, r.centerX() + cw / 2f, y + cardH)
        c.drawRoundRect(card, 14f * s, 14f * s, Paint(Paint.ANTI_ALIAS_FLAG).apply { color = Color.WHITE })
        var cy = y + 10f * s
        val lp = paint(17f * s, SLATE600)
        for ((lab, v, tone) in listOf(Triple("Cần chuyển", need, INK), Triple("Đã nhận", got, INK), Triple("Còn thiếu", missing, DANGER))) {
            if (lab == "Còn thiếu") {
                c.drawLine(card.left + 16f * s, cy + 6f * s, card.right - 16f * s, cy + 6f * s, Paint().apply { color = LINE })
                cy += 12f * s
            }
            val vp = paint(if (lab == "Còn thiếu") 21f * s else 18f * s, tone, bold = true, align = Paint.Align.RIGHT)
            c.drawText(lab, card.left + 16f * s, cy + 20f * s, lp)
            c.drawText(fmt(v), card.right - 16f * s, cy + 20f * s, vp)
            cy += 26f * s
        }
        y += cardH + 14f * s
        fitText(c, "Vui lòng chờ thu ngân hướng dẫn thanh toán phần còn lại", note, r.centerX(), y + note.textSize, r.width() * 0.92f)
    }

    private fun drawQrPanel(c: Canvas, r: RectF, j: JSONObject, s: Float, qr: Bitmap?) {
        c.drawRect(r, Paint().apply { color = BRAND50 })
        val total = j.optDouble("total", 0.0)
        val amount = if (j.has("qrAmount")) j.optDouble("qrAmount", 0.0) else due(j)
        val split = amount + 0.5 < total
        val info = listOf(
            "Ngân hàng" to j.optString("bankName", ""),
            "Chủ tài khoản" to j.optString("accountName", ""),
            "Số tài khoản" to j.optString("accountNo", ""),
            "Nội dung" to j.optString("transferNote", ""),
        ).filter { it.second.isNotBlank() }
        val sideInfo = r.width() > r.height() * 1.35f && info.isNotEmpty()
        val titleP = paint(20f * s, INK, bold = true, align = Paint.Align.CENTER)
        val amountP = paint(40f * s, BRAND800, bold = true, align = Paint.Align.CENTER)
        val splitP = paint(14f * s, SLATE600, align = Paint.Align.CENTER)
        val infoRowH = 22f * s
        val statusH = 26f * s
        val header = titleP.textSize * 1.3f + amountP.textSize * 1.15f + (if (split) splitP.textSize * 1.5f else 0f) + 10f * s
        val reserved = header + 10f * s + statusH + 28f * s + (if (sideInfo) 0f else info.size * infoRowH + 10f * s)
        val box = minOf(if (sideInfo) r.width() * 0.5f else r.width() * 0.78f, r.height() - reserved).coerceIn(120f, 640f)
        val contentH = header + box + 10f * s + (if (sideInfo) 0f else info.size * infoRowH + 10f * s) + statusH
        var y = r.top + maxOf(10f * s, (r.height() - contentH) / 2f)
        fitText(c, "Quét mã để chuyển khoản", titleP, r.centerX(), y + titleP.textSize, r.width() * 0.92f)
        y += titleP.textSize * 1.3f
        fitText(c, fmt(amount), amountP, r.centerX(), y + amountP.textSize * 0.95f, r.width() * 0.92f)
        y += amountP.textSize * 1.15f
        if (split) {
            val parts = mutableListOf("Tổng đơn ${fmt(total)}")
            val arr = j.optJSONArray("payments")
            if (arr != null) {
                for (i in 0 until arr.length()) {
                    val o = arr.optJSONObject(i) ?: continue
                    val a = o.optDouble("amount", 0.0)
                    if (a > 0.5) parts.add("${o.optString("label", "")} ${fmt(a)}")
                }
            }
            fitText(c, parts.joinToString(" · "), splitP, r.centerX(), y + splitP.textSize, r.width() * 0.92f)
            y += splitP.textSize * 1.5f
        }
        y += 10f * s
        val infoW = if (sideInfo) minOf(r.width() - box - 60f * s, 300f * s) else 0f
        val groupW = if (sideInfo) box + 20f * s + infoW else box
        val qrLeft = r.centerX() - groupW / 2f
        val qrRect = RectF(qrLeft, y, qrLeft + box, y + box)
        val shadow = Paint(Paint.ANTI_ALIAS_FLAG).apply { color = Color.WHITE; setShadowLayer(14f * s, 0f, 4f * s, Color.argb(30, 0, 0, 0)) }
        c.drawRoundRect(qrRect, 16f * s, 16f * s, shadow)
        val inner = RectF(qrRect.left + 8f * s, qrRect.top + 8f * s, qrRect.right - 8f * s, qrRect.bottom - 8f * s)
        if (qr != null) {
            // Ảnh QR nét (không lọc mờ) — điện thoại đọc được cả khi màn nhỏ.
            c.drawBitmap(qr, null, inner, Paint().apply { isFilterBitmap = false })
        } else {
            val p = paint(16f * s, MUTED, align = Paint.Align.CENTER)
            c.drawText("Đang tạo mã QR…", inner.centerX(), inner.centerY(), p)
        }
        val ik = paint(14.5f * s, SLATE600)
        val iv = paint(14.5f * s, INK, bold = true)
        if (sideInfo) {
            var iy = y + (box - info.size * infoRowH * 2) / 2f
            val ix = qrRect.right + 20f * s
            for ((k, v) in info) {
                c.drawText(k, ix, iy + infoRowH * 0.75f, ik)
                iy += infoRowH
                c.drawText(ellipsize(v, iv, infoW), ix, iy + infoRowH * 0.75f, iv)
                iy += infoRowH
            }
            y += box + 10f * s
        } else {
            y += box + 10f * s
            for ((k, v) in info) {
                val t = "$k: $v"
                val p = paint(14.5f * s, INK, align = Paint.Align.CENTER)
                c.drawText(ellipsize(t, p, r.width() * 0.92f), r.centerX(), y + infoRowH * 0.75f, p)
                y += infoRowH
            }
            y += 10f * s
        }
        val received = j.optBoolean("qrReceived", false)
        val provider = j.optString("qrProvider", "")
        val (text, color) = when {
            received -> "✓ Đã nhận tiền — đang hoàn tất đơn" to BRAND800
            provider == "tingee" || provider == "momo" -> "Đang chờ ngân hàng xác nhận…" to BRAND700
            else -> "Chuyển xong, vui lòng báo thu ngân để xác nhận" to Color.parseColor("#334155")
        }
        fitText(c, text, paint(15f * s, color, bold = true, align = Paint.Align.CENTER), r.centerX(), y + statusH * 0.7f, r.width() * 0.92f)
    }

    // ───────────────────────── Đã thanh toán / cảm ơn ─────────────────────────

    private fun drawPaid(c: Canvas, r: RectF, j: JSONObject, s: Float) {
        val g = Paint().apply {
            shader = LinearGradient(0f, r.top, 0f, r.bottom, BRAND50, Color.WHITE, Shader.TileMode.CLAMP)
        }
        c.drawRect(r, g)
        val icon = 108f * s
        val title = paint(32f * s, BRAND800, bold = true, align = Paint.Align.CENTER)
        val amount = paint(44f * s, INK, bold = true, align = Paint.Align.CENTER)
        val orderNo = j.optString("orderNo", "").trim()
        val noP = paint(15f * s, MUTED, align = Paint.Align.CENTER)
        val cardH = estimatePaymentsH(j, s)
        val blockH = icon + 16f * s + title.textSize * 1.3f + 6f * s + amount.textSize * 1.2f +
            (if (orderNo.isNotEmpty()) noP.textSize * 1.4f else 0f) + (if (cardH > 0) 14f * s + cardH else 0f)
        var y = r.top + (r.height() - blockH) / 2f
        c.drawCircle(r.centerX(), y + icon / 2f, icon / 2f, Paint(Paint.ANTI_ALIAS_FLAG).apply { color = BRAND600 })
        val tick = Paint(Paint.ANTI_ALIAS_FLAG).apply {
            color = Color.WHITE; style = Paint.Style.STROKE; strokeWidth = 10f * s
            strokeCap = Paint.Cap.ROUND; strokeJoin = Paint.Join.ROUND
        }
        val cx = r.centerX()
        val cy = y + icon / 2f
        val path = android.graphics.Path().apply {
            moveTo(cx - icon * 0.22f, cy + icon * 0.02f)
            lineTo(cx - icon * 0.05f, cy + icon * 0.18f)
            lineTo(cx + icon * 0.24f, cy - icon * 0.16f)
        }
        c.drawPath(path, tick)
        y += icon + 16f * s
        fitText(c, "Thanh toán thành công", title, r.centerX(), y + title.textSize, r.width() * 0.9f)
        y += title.textSize * 1.3f + 6f * s
        fitText(c, fmt(j.optDouble("total", 0.0)), amount, r.centerX(), y + amount.textSize, r.width() * 0.9f)
        y += amount.textSize * 1.2f
        if (orderNo.isNotEmpty()) {
            c.drawText("Hóa đơn $orderNo", r.centerX(), y + noP.textSize, noP)
            y += noP.textSize * 1.4f
        }
        if (cardH > 0) drawPaymentsCard(c, r, y + 14f * s, j, s)
    }

    private fun drawThanks(c: Canvas, r: RectF, j: JSONObject, s: Float) {
        drawGradient(c, r, BRAND50)
        val store = storeName(j)
        val logo = 120f * s
        val rows = mutableListOf(
            Row("Cảm ơn quý khách!", paint(40f * s, BRAND700, bold = true), 8f * s),
            Row("Hẹn gặp lại quý khách", paint(20f * s, SLATE600), if (store.isNotEmpty()) 18f * s else 0f),
        )
        if (store.isNotEmpty()) rows.add(Row(store, paint(16f * s, MUTED)))
        drawCenteredRows(c, r, rows, topBlock = logo + 22f * s) { top ->
            drawLogo(c, r.centerX(), top + logo / 2f, logo, store)
        }
    }
}
