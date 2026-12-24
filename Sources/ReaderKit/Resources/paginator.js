// Inkback 分頁程式：注入每一章（在獨立的 JavaScript 世界裡執行，書本身的程式碰不到）。
// 用 CSS 多欄把一章切成一頁一頁：橫排書的頁往右排，直排書的頁往下排（vertical-rl 的多欄方向）。
// 原生程式呼叫 window.inkback 的函式，結果一律回傳 JSON 字串。
(function () {
  'use strict';
  if (window.inkback) return;

  var S = {
    axis: 'x',        // 'x'：頁往右排；'y'：頁往下排；'x-rtl'：頁往左排（直排但多欄沒有生效時）
    stride: 1,        // 一頁的寬（或高），CSS 像素
    count: 1,
    page: 0,
    vertical: false,
    negativeRTL: true,
    nodes: null,
    index: null,
    totalChars: 0,
    scrolling: false
  };

  function post(msg) {
    try { window.webkit.messageHandlers.inkback.postMessage(msg); } catch (e) {}
  }

  function scroller() { return document.scrollingElement || document.documentElement; }

  function writingModeOf(el) {
    if (!el) return '';
    var cs = getComputedStyle(el);
    return cs.writingMode || cs.webkitWritingMode || '';
  }

  function isVerticalMode(m) {
    return typeof m === 'string' && (m.indexOf('vertical') === 0 || m.indexOf('tb') === 0);
  }

  function setImportant(el, k, v) { el.style.setProperty(k, v, 'important'); }

  function setCSS(css) {
    var el = document.getElementById('inkback-style');
    if (!el) {
      el = document.createElement('style');
      el.id = 'inkback-style';
      (document.head || document.documentElement).appendChild(el);
    }
    el.textContent = css;
  }

  function layout() {
    var html = document.documentElement;
    var body = document.body;
    // 先清掉上次的設定，才量得到書本身的排版方向
    ['column-width', 'column-gap', 'column-fill', 'columns', 'width', 'height', 'writing-mode',
     '-webkit-writing-mode', 'overflow', 'margin', 'padding'].forEach(function (k) { html.style.removeProperty(k); });

    var W = window.innerWidth, H = window.innerHeight;
    S.vertical = isVerticalMode(writingModeOf(body)) || isVerticalMode(writingModeOf(html));

    setImportant(html, 'margin', '0');
    setImportant(html, 'padding', '0');
    setImportant(html, 'overflow', 'hidden');
    setImportant(html, 'width', W + 'px');
    setImportant(html, 'height', H + 'px');
    setImportant(html, 'column-gap', '0px');
    setImportant(html, 'column-fill', 'auto');
    if (S.vertical) {
      setImportant(html, 'writing-mode', 'vertical-rl');
      setImportant(html, '-webkit-writing-mode', 'vertical-rl');
      setImportant(html, 'column-width', H + 'px');
    } else {
      setImportant(html, 'column-width', W + 'px');
    }
    if (body) {
      setImportant(body, 'margin', '0');
      setImportant(body, 'padding', '0');
    }

    var sc = scroller();
    // 判斷頁往哪個方向排：實際量排出來的大小
    var sw = sc.scrollWidth, sh = sc.scrollHeight;
    if (S.vertical && sh > H + 1) {
      S.axis = 'y'; S.stride = H; S.count = Math.max(1, Math.ceil((sh - 1) / H));
    } else if (sw > W + 1) {
      S.axis = S.vertical ? 'x-rtl' : 'x'; S.stride = W; S.count = Math.max(1, Math.ceil((sw - 1) / W));
    } else {
      S.axis = S.vertical ? 'y' : 'x'; S.stride = S.vertical ? H : W; S.count = 1;
    }
    if (S.axis === 'x-rtl') {
      // WebKit 新版：由右往左時 scrollLeft 從 0 往負數走；舊版是從最大值往 0 走
      var before = sc.scrollLeft;
      sc.scrollLeft = -10;
      S.negativeRTL = sc.scrollLeft < 0;
      sc.scrollLeft = before;
    }
    S.nodes = null;
    S.index = null;
    trimTrailing();
    return S.count;
  }

  // 章尾的空白（段落下緣的間距）可能多撐出一頁：沒有內容的頁不算
  function trimTrailing() {
    if (S.count < 2 || !document.body) return;
    var last = -1;
    var els = document.body.querySelectorAll('img, svg, video, canvas, hr, table, object, iframe, math');
    for (var k = 0; k < els.length; k++) {
      var r = els[k].getBoundingClientRect();
      if (!measurable(r)) continue;
      var corner = S.axis === 'x-rtl' ? { left: r.left, right: r.left + 1, top: r.top }
                                      : { left: r.right - 1, right: r.right, top: r.bottom - 1 };
      last = Math.max(last, pageOfRect(corner));
    }
    var ns = nodes();
    for (var j = ns.length - 1; j >= 0; j--) {
      if (!/\S/.test(ns[j].n.data)) continue;
      var p = nodeLastPage(ns[j].n);
      if (p !== null) { last = Math.max(last, p); break; }
    }
    if (last >= 0 && last + 1 < S.count) S.count = last + 1;
  }

  function rtlScrolled() {
    var sl = scroller().scrollLeft;
    if (S.negativeRTL) return -sl;
    return (scroller().scrollWidth - S.stride) - sl;
  }

  function scrollToPage(p) {
    p = Math.max(0, Math.min(S.count - 1, p | 0));
    S.page = p;
    var sc = scroller();
    S.scrolling = true;
    if (S.axis === 'y') { sc.scrollLeft = 0; sc.scrollTop = p * S.stride; }
    else if (S.axis === 'x') { sc.scrollTop = 0; sc.scrollLeft = p * S.stride; }
    else {
      sc.scrollTop = 0;
      sc.scrollLeft = S.negativeRTL ? -p * S.stride : (sc.scrollWidth - S.stride) - p * S.stride;
    }
    S.scrolling = false;
    return p;
  }

  // 選取文字時 WebKit 可能自動捲動；捲回目前的頁
  window.addEventListener('scroll', function () {
    if (S.scrolling) return;
    var sc = scroller();
    var want = S.page * S.stride;
    var now = S.axis === 'y' ? sc.scrollTop : (S.axis === 'x' ? sc.scrollLeft : rtlScrolled());
    if (Math.abs(now - want) > 0.5) scrollToPage(S.page);
  }, { passive: true });

  function pageOfRect(r) {
    var sc = scroller();
    var v;
    if (S.axis === 'y') v = r.top + sc.scrollTop;
    else if (S.axis === 'x') v = r.left + sc.scrollLeft;
    else v = (S.stride - r.right) + rtlScrolled();
    return Math.max(0, Math.min(S.count - 1, Math.floor((v + 0.5) / S.stride)));
  }

  function measurable(rect) { return rect && (rect.width > 0 || rect.height > 0); }

  function nodes() {
    if (S.nodes) return S.nodes;
    var out = [];
    var acc = 0;
    if (document.body) {
      var w = document.createTreeWalker(document.body, NodeFilter.SHOW_TEXT, null);
      var n;
      while ((n = w.nextNode())) {
        out.push({ n: n, start: acc });
        acc += n.data.length;
      }
    }
    S.nodes = out;
    S.totalChars = acc;
    return out;
  }

  var range = null;
  function charPage(n, i) {
    if (!range) range = document.createRange();
    range.setStart(n, i);
    range.setEnd(n, Math.min(i + 1, n.data.length));
    var rs = range.getClientRects();
    for (var k = 0; k < rs.length; k++) if (measurable(rs[k])) return pageOfRect(rs[k]);
    return null;
  }

  function nodeRects(n) {
    if (!range) range = document.createRange();
    range.selectNodeContents(n);
    return range.getClientRects();
  }

  function nodeLastPage(n) {
    var rs = nodeRects(n);
    for (var k = rs.length - 1; k >= 0; k--) if (measurable(rs[k])) return pageOfRect(rs[k]);
    return null;
  }

  function nodeFirstPage(n) {
    var rs = nodeRects(n);
    for (var k = 0; k < rs.length; k++) if (measurable(rs[k])) return pageOfRect(rs[k]);
    return null;
  }

  // 第 p 頁的第一個字，在第幾個文字節點的第幾個字；從第 from 個節點開始找
  function firstOnPage(p, from) {
    var ns = nodes();
    for (var j = from || 0; j < ns.length; j++) {
      var e = ns[j];
      var len = e.n.data.length;
      if (!len) continue;
      var last = nodeLastPage(e.n);
      if (last === null || last < p) continue;
      var lo = 0, hi = len - 1;
      while (lo < hi) {
        var mid = (lo + hi) >> 1;
        var k = mid, pg = charPage(e.n, k);
        while (pg === null && k < hi) { k++; pg = charPage(e.n, k); }
        if (pg === null || pg >= p) hi = mid; else lo = k + 1;
      }
      return { node: j, offset: e.start + lo };
    }
    return { node: ns.length, offset: S.totalChars };
  }

  // 第 p 頁的第一個字，是全章第幾個字
  function offsetForPage(p) { return firstOnPage(p, 0).offset; }

  // 全章第 o 個字在第幾頁
  function pageForOffset(o) {
    var ns = nodes();
    if (!ns.length) return 0;
    var idx = -1;
    for (var j = 0; j < ns.length; j++) {
      if (o < ns[j].start + ns[j].n.data.length) { idx = j; break; }
    }
    if (idx < 0) return S.count - 1;
    for (var j2 = idx; j2 < ns.length; j2++) {
      var e = ns[j2];
      var from = (j2 === idx) ? Math.max(0, o - e.start) : 0;
      var len = e.n.data.length;
      for (var i = from; i < len && i - from < 64; i++) {
        var pg = charPage(e.n, i);
        if (pg !== null) return pg;
      }
      var fp = nodeFirstPage(e.n);
      if (fp !== null && j2 > idx) return fp;
    }
    return S.count - 1;
  }

  function pageForFragment(id) {
    var el = document.getElementById(id);
    if (!el) { var named = document.getElementsByName(id); el = named && named[0]; }
    if (!el) return null;
    var rs = el.getClientRects();
    var r = rs.length ? rs[0] : el.getBoundingClientRect();
    return pageOfRect(r);
  }

  function resolve(target) {
    if (!target) return S.page;
    switch (target.type) {
      case 'page': return target.value;
      case 'last': return S.count - 1;
      case 'offset': return pageForOffset(target.value);
      case 'fraction': return Math.floor(Math.max(0, Math.min(0.9999, target.value)) * S.count);
      case 'fragment': { var p = pageForFragment(target.value); return p === null ? 0 : p; }
      default: return 0;
    }
  }

  // 第 j 個文字節點出自原書第幾頁（Inkback 做的書，段落有 data-page）
  function sourcePage(j) {
    var e = nodes()[j];
    var el = e && e.n.parentElement && e.n.parentElement.closest('[data-page]');
    var p = el ? parseInt(el.getAttribute('data-page'), 10) : NaN;
    return isNaN(p) ? null : p;
  }

  function info() {
    nodes();
    var first = firstOnPage(S.page, 0);
    var next = S.page + 1 < S.count ? firstOnPage(S.page + 1, first.node).offset : S.totalChars;
    return JSON.stringify({
      count: S.count, page: S.page, vertical: S.vertical, axis: S.axis,
      offset: first.offset, end: next, totalChars: S.totalChars, source: sourcePage(first.node),
      width: window.innerWidth, height: window.innerHeight
    });
  }

  // ---- 螢光筆與搜尋標示 ----
  // 用 CSS Custom Highlight 畫：只上色，不動書的內容，也不影響分頁

  var marks = [];       // { id, start, end, name }：name 是 ::highlight() 的名字
  var drawn = [];       // 目前畫著的名字

  function canHighlight() { return !!(window.CSS && CSS.highlights && window.Highlight); }

  // 全章第 o 個字在哪個節點；isEnd：o 是一段文字的結尾，算在前一個字的節點裡
  function locate(o, isEnd) {
    var ns = nodes();
    var lo = 0, hi = ns.length - 1, at = -1;
    while (lo <= hi) {
      var mid = (lo + hi) >> 1;
      if (isEnd ? ns[mid].start < o : ns[mid].start <= o) { at = mid; lo = mid + 1; } else hi = mid - 1;
    }
    if (at < 0) return null;
    return { n: ns[at].n, i: Math.max(0, Math.min(o - ns[at].start, ns[at].n.data.length)) };
  }

  function rangeFor(start, end) {
    var a = locate(start, false), b = locate(end, true);
    if (!a || !b || end <= start) return null;
    var r = document.createRange();
    r.setStart(a.n, a.i);
    r.setEnd(b.n, b.i);
    return r;
  }

  function drawMarks() {
    if (!canHighlight()) return false;
    drawn.forEach(function (n) { CSS.highlights.delete(n); });
    drawn = [];
    var groups = {};
    marks.forEach(function (m) {
      m.range = rangeFor(m.start, m.end);
      if (!m.range) return;
      if (!groups[m.name]) {
        groups[m.name] = new Highlight();
        groups[m.name].priority = m.id ? 0 : 1;       // 搜尋標示畫在螢光筆上面
      }
      groups[m.name].add(m.range);
    });
    Object.keys(groups).forEach(function (n) { CSS.highlights.set(n, groups[n]); drawn.push(n); });
    return true;
  }

  // 改了螢光筆，WebKit 只重畫一部分：拿掉的還留著、底線缺一截。
  // 根元素的背景位置一變，就會整頁重畫（只有底色、沒有背景圖，看不出差別）
  var flip = false;
  function repaintAll() {
    flip = !flip;
    setImportant(document.documentElement, 'background-position', flip ? '1px 0px' : '0px 0px');
  }

  // 等畫面真的畫好。蓋在後面的頁面不一定會收到 requestAnimationFrame，所以最多等 150 毫秒
  function afterPaint(value) {
    return new Promise(function (resolve) {
      var done = function () { resolve(value); };
      requestAnimationFrame(function () { requestAnimationFrame(done); });
      setTimeout(done, 150);
    });
  }

  // 一段範圍在畫面上的外框（只算目前這頁看得到的部分）
  function visibleBox(r) {
    var W = window.innerWidth, H = window.innerHeight, box = null, rs = r.getClientRects();
    for (var k = 0; k < rs.length; k++) {
      if (!measurable(rs[k])) continue;
      var l = Math.max(0, rs[k].left), t = Math.max(0, rs[k].top), rt = Math.min(W, rs[k].right), b = Math.min(H, rs[k].bottom);
      if (rt - l < 0.5 || b - t < 0.5) continue;
      box = box ? { l: Math.min(box.l, l), t: Math.min(box.t, t), r: Math.max(box.r, rt), b: Math.max(box.b, b) } : { l: l, t: t, r: rt, b: b };
    }
    return box;
  }

  function markAt(x, y) {
    for (var j = marks.length - 1; j >= 0; j--) {
      if (!marks[j].id || !marks[j].range) continue;
      var rs = marks[j].range.getClientRects();
      for (var k = 0; k < rs.length; k++) {
        if (x >= rs[k].left - 1 && x <= rs[k].right + 1 && y >= rs[k].top - 1 && y <= rs[k].bottom + 1) return marks[j];
      }
    }
    return null;
  }

  // ---- 選取文字 ----

  function slice(a, b) {
    var ns = nodes(), out = '';
    for (var j = 0; j < ns.length && ns[j].start < b; j++) {
      var s = ns[j].start, d = ns[j].n.data;
      if (s + d.length > a) out += d.slice(Math.max(0, a - s), b - s);
    }
    return out;
  }

  // 選取範圍的一端，是全章第幾個字
  function offsetOf(container, i) {
    var ns = nodes();
    if (container.nodeType === 3) {
      if (!S.index) { S.index = new Map(); ns.forEach(function (e) { S.index.set(e.n, e.start); }); }
      var at = S.index.get(container);
      if (at !== undefined) return at + i;
    }
    var point = document.createRange();
    point.setStart(container, i);
    point.collapse(true);
    for (var j = 0; j < ns.length; j++) if (point.comparePoint(ns[j].n, 0) >= 0) return ns[j].start;
    return S.totalChars;
  }

  function report(type, start, end, range, id) {
    var box = visibleBox(range);
    if (!box) {
      // 量不到字的外框（少數字型）：至少知道在哪裡
      var c = range.getBoundingClientRect();
      var x = Math.max(0, Math.min(window.innerWidth - 1, c.left)), y = Math.max(0, Math.min(window.innerHeight - 1, c.top));
      box = { l: x, t: y, r: x + Math.max(1, c.width), b: y + Math.max(1, c.height) };
    }
    var el = range.startContainer.nodeType === 1 ? range.startContainer : range.startContainer.parentElement;
    var source = el && el.closest ? el.closest('[data-page]') : null;
    post({
      type: type, start: start, end: end, text: slice(start, Math.min(end, start + 20000)), id: id || '',
      page: source ? source.getAttribute('data-page') : '',
      x: box.l, y: box.t, w: box.r - box.l, h: box.b - box.t
    });
  }

  function reportSelection() {
    var sel = window.getSelection();
    if (!sel || sel.isCollapsed || !sel.rangeCount) return;
    var r = sel.getRangeAt(0);
    var a = offsetOf(r.startContainer, r.startOffset), b = offsetOf(r.endContainer, r.endOffset);
    var text = slice(a, b);
    var lead = text.length - text.replace(/^\s+/, '').length, tail = text.length - text.replace(/\s+$/, '').length;
    if (lead >= text.length) return;
    report('selection', a + lead, b - tail, r);
  }

  // 按下時已經有選取的文字：這一下是要取消選取，不要當成點書頁
  var hadSelection = false;
  window.addEventListener('mousedown', function (e) {
    var sel = window.getSelection();
    hadSelection = !!sel && !sel.isCollapsed && e.detail < 2;
  }, true);

  window.addEventListener('mouseup', function (e) {
    if (e.button === 0) setTimeout(reportSelection, 0);
  }, true);

  document.addEventListener('click', function (e) {
    if (e.defaultPrevented || e.button !== 0) return;
    var sel = window.getSelection();
    if (sel && !sel.isCollapsed) return;
    if (hadSelection) { hadSelection = false; return; }
    var t = e.target;
    if (t && t.closest && t.closest('a[href]')) return;
    var m = markAt(e.clientX, e.clientY);
    if (m) report('mark', m.start, m.end, m.range, m.id);
    else post({ type: 'tap', x: e.clientX, y: e.clientY });
  }, false);

  window.inkback = {
    // 套用樣式、重新分頁，再捲到 target 指定的頁
    apply: function (css, target) {
      setCSS(css);
      layout();
      scrollToPage(resolve(target));
      return info();
    },
    go: function (target) {
      scrollToPage(resolve(target));
      return info();
    },
    info: info,
    styled: function () { return !!document.getElementById('inkback-style') && !!document.documentElement.style.columnWidth; },
    clearSelection: function () {
      var sel = window.getSelection();
      if (sel) sel.removeAllRanges();
      return '{}';
    },
    // 換掉全部標記：[{ id, start, end, name }]
    setMarks: function (list) {
      marks = list.map(function (m) { return { id: m.id, start: m.start, end: m.end, name: m.name }; });
      var before = drawn.length, ok = drawMarks() ? '1' : '0';
      if (!before && !drawn.length) return ok;       // 本來就沒有、現在也沒有：不用重畫
      repaintAll();
      return afterPaint(ok);
    },
    // 測試用：選取一段文字，和使用者用滑鼠選的一樣
    select: function (start, end) {
      var r = rangeFor(start, end), sel = window.getSelection();
      if (!r || !sel) return null;
      sel.removeAllRanges();
      sel.addRange(r);
      reportSelection();
      return slice(start, end);
    },
    // 測試用：第 start 到 end 個字在畫面上的外框
    box: function (start, end) {
      var r = rangeFor(start, end), b = r && visibleBox(r);
      return b ? JSON.stringify({ x: b.l, y: b.t, w: b.r - b.l, h: b.b - b.t }) : null;
    },
    // 測試用：直接用目前狀態算
    pageForOffset: function (o) { return pageForOffset(o); },
    offsetForPage: function (p) { return offsetForPage(p); }
  };
  post({ type: 'ready' });
})();
