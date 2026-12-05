// Safari runs this file in the shared page before the Cargo Share extension opens
// (NSExtensionJavaScriptPreprocessingFile). It captures the page as the person
// sees it, signed in, so Import from Link reads the real list and not the page
// the site shows a signed-out visitor.
//
// The capture is a small HTML document: the title, the site name, the JSON-LD
// blocks and the visible text with its block structure. It holds no attributes,
// scripts, styles, hidden elements or ad slots. The resident filters it again.
var CargoShareCapture = function () {};

CargoShareCapture.prototype = {
  maxCharacters: 120000,

  skippedTags: {
    SCRIPT: 1, STYLE: 1, NOSCRIPT: 1, TEMPLATE: 1, SVG: 1, IFRAME: 1, CANVAS: 1, VIDEO: 1, AUDIO: 1,
    OBJECT: 1, EMBED: 1, BUTTON: 1, SELECT: 1, FORM: 1, NAV: 1, HEADER: 1, FOOTER: 1, ASIDE: 1,
    DIALOG: 1, INPUT: 1, TEXTAREA: 1, MATH: 1, IMG: 1, PICTURE: 1
  },

  keptTags: {
    MAIN: 1, ARTICLE: 1, SECTION: 1, DIV: 1, P: 1, UL: 1, OL: 1, LI: 1, DL: 1, DT: 1, DD: 1, H1: 1, H2: 1,
    H3: 1, H4: 1, H5: 1, H6: 1, TABLE: 1, TR: 1, TD: 1, TH: 1, BLOCKQUOTE: 1, FIGURE: 1, FIGCAPTION: 1,
    BR: 1, PRE: 1
  },

  internalWords: {
    ad: 1, ads: 1, adv: 1, advert: 1, adverts: 1, advertisement: 1, advertising: 1, adslot: 1, adunit: 1,
    adcontainer: 1, adwrapper: 1, dfp: 1, gpt: 1, sponsor: 1, sponsored: 1, promo: 1, promoted: 1,
    outbrain: 1, taboola: 1, cookie: 1, cookies: 1, consent: 1, paywall: 1, modal: 1, popup: 1,
    newsletter: 1, toast: 1, error: 1, errors: 1
  },

  hiddenRoles: {
    dialog: 1, alertdialog: 1, alert: 1, banner: 1, navigation: 1, complementary: 1, contentinfo: 1, search: 1
  },

  escape: function (text) {
    return text.replace(/&/g, "&amp;").replace(/</g, "&lt;").replace(/>/g, "&gt;");
  },

  isInternal: function (element) {
    if (element.hidden || element.getAttribute("aria-hidden") === "true" || element.getAttribute("aria-modal") === "true") {
      return true;
    }
    var role = (element.getAttribute("role") || "").toLowerCase();
    if (this.hiddenRoles[role]) { return true; }
    var names = element.getAttributeNames ? element.getAttributeNames() : [];
    for (var n = 0; n < names.length; n++) {
      if (names[n] === "data-ad" || names[n].indexOf("data-ad-") === 0) { return true; }
    }
    var marks = [element.getAttribute("class") || "", element.id || "", element.getAttribute("data-testid") || ""];
    for (var m = 0; m < marks.length; m++) {
      var words = String(marks[m]).toLowerCase().split(/[^a-z0-9]+/);
      for (var w = 0; w < words.length; w++) {
        var word = words[w];
        if (this.internalWords[word] || word.indexOf("advert") === 0 || word.indexOf("adslot") === 0 || word.indexOf("adunit") === 0) {
          return true;
        }
      }
    }
    var style = window.getComputedStyle ? window.getComputedStyle(element) : null;
    if (style && (style.display === "none" || style.visibility === "hidden")) { return true; }
    return false;
  },

  walk: function (node, out) {
    if (out.size > this.maxCharacters) { return; }
    if (node.nodeType === 3) {
      var text = node.nodeValue;
      if (text && /\S/.test(text)) { out.add(this.escape(text)); }
      return;
    }
    if (node.nodeType !== 1) { return; }
    var tag = node.tagName.toUpperCase();
    if (this.skippedTags[tag] || this.isInternal(node)) { return; }
    var kept = this.keptTags[tag] ? tag.toLowerCase() : null;
    if (kept === "br") { out.add("<br>"); return; }
    if (kept) { out.add("<" + kept + ">"); }
    for (var child = node.firstChild; child; child = child.nextSibling) {
      this.walk(child, out);
    }
    if (kept) { out.add("</" + kept + ">"); }
  },

  capture: function () {
    var head = ["<title>" + this.escape(document.title || "") + "</title>"];
    var metas = document.querySelectorAll("meta[property='og:site_name'], meta[property='og:title'], meta[name='application-name']");
    for (var i = 0; i < metas.length; i++) {
      var key = metas[i].getAttribute("property") || metas[i].getAttribute("name");
      var content = metas[i].getAttribute("content") || "";
      head.push("<meta property=\"" + key + "\" content=\"" + this.escape(content).replace(/"/g, "&quot;") + "\">");
    }
    var budget = 20000;
    var blocks = document.querySelectorAll("script[type='application/ld+json']");
    for (var j = 0; j < blocks.length && budget > 0; j++) {
      var json = blocks[j].textContent || "";
      if (json.length > budget || json.indexOf("</") >= 0) { continue; }
      budget -= json.length;
      head.push("<script type=\"application/ld+json\">" + json + "</script>");
    }
    var out = {
      pieces: [],
      size: 0,
      add: function (piece) { this.pieces.push(piece); this.size += piece.length; }
    };
    if (document.body) { this.walk(document.body, out); }
    return "<html><head>" + head.join("") + "</head><body>" + out.pieces.join("") + "</body></html>";
  },

  run: function (parameters) {
    var result = { url: document.URL, title: document.title || "", html: "" };
    try {
      result.html = this.capture();
    } catch (e) {
      result.html = "";
    }
    parameters.completionFunction(result);
  },

  finalize: function (parameters) {}
};

var ExtensionPreprocessingJS = new CargoShareCapture();
