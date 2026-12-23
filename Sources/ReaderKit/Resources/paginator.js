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

  // 第 p 頁的第一個字，是全章第幾個字
  function offsetForPage(p) {
    var ns = nodes();
    for (var j = 0; j < ns.length; j++) {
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
      return e.start + lo;
    }
    return S.totalChars;
  }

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

  function info() {
    nodes();
    return JSON.stringify({
      count: S.count, page: S.page, vertical: S.vertical, axis: S.axis,
      offset: offsetForPage(S.page), totalChars: S.totalChars,
      width: window.innerWidth, height: window.innerHeight
    });
  }

  document.addEventListener('click', function (e) {
    if (e.defaultPrevented || e.button !== 0) return;
    var sel = window.getSelection();
    if (sel && !sel.isCollapsed) return;
    var t = e.target;
    if (t && t.closest && t.closest('a[href]')) return;
    post({ type: 'tap', x: e.clientX, y: e.clientY });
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
    // 測試用：直接用目前狀態算
    pageForOffset: function (o) { return pageForOffset(o); },
    offsetForPage: function (p) { return offsetForPage(p); }
  };
  post({ type: 'ready' });
})();
