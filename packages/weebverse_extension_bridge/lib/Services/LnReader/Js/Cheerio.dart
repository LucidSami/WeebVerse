import 'dart:convert';

import 'package:flutter_qjs/flutter_qjs.dart';
import 'package:html/dom.dart';
import 'package:html/parser.dart';

import 'DomSelector.dart';

class JsCheerio {
  late JavascriptRuntime runtime;
  final Map<int, Element?> _elements = {};
  int _elementKey = 0;

  JsCheerio(this.runtime);

  void init() {
    runtime.onMessage('load', (dynamic args) {
      if (_elements.length > 5000) {
        _elements.clear();
        _elementKey = 0;
      }
      final html = args[0];
      final doc = parse(html);
      _elementKey++;
      _elements[_elementKey] = doc.documentElement ?? doc.body;
      return _elementKey;
    });

    runtime.onMessage('element_call', (dynamic args) {
      final method = args[0] as String;
      final key = args[1] as int;
      final element = _elements[key];

      if (element == null) return null;

      final methodArgs = args.length > 2 ? args[2] : [];

      dynamic result;

      switch (method) {
        case 'text':
          result = element.text;
          break;
        case 'html':
        case 'innerHtml':
          result = element.innerHtml;
          break;
        case 'outerHtml':
          result = element.outerHtml;
          break;
        case 'addClass':
          element.classes.add(methodArgs[0]);
          break;
        case 'removeClass':
          element.classes.remove(methodArgs[0]);
          break;
        case 'hasClass':
          result = element.classes.contains(methodArgs[0]);
          break;
        case 'attr':
          final attrName = methodArgs[0].toString();
          result = element.attributes[attrName] ??
              element.attributes[attrName.toLowerCase()];
          break;
        case 'setAttr':
          element.attributes[methodArgs[0]] = methodArgs[1];
          break;
        case 'removeAttr':
          element.attributes.remove(methodArgs[0]);
          break;
        case 'val':
          result = element.attributes['value'] ?? '';
          break;
        case 'setVal':
          element.attributes['value'] = methodArgs[0];
          break;
        case 'children':
          final children = element.children;
          List<int> keys = [];
          for (var child in children) {
            _elementKey++;
            _elements[_elementKey] = child;
            keys.add(_elementKey);
          }
          result = jsonEncode(keys);
          break;
        case 'parent':
          final parent = element.parent;
          if (parent != null) {
            _elementKey++;
            _elements[_elementKey] = parent;
            result = _elementKey;
          }
          break;
        case 'find':
          final selector = methodArgs[0];
          final elements = element.select(selector);
          List<int> keys = [];
          for (var el in elements ?? []) {
            _elementKey++;
            _elements[_elementKey] = el;
            keys.add(_elementKey);
          }
          result = jsonEncode(keys);
          break;
        case 'first':
          final first = element.children.firstOrNull;
          if (first != null) {
            _elementKey++;
            _elements[_elementKey] = first;
            result = _elementKey;
          }
          break;
        case 'last':
          final last = element.children.lastOrNull;
          if (last != null) {
            _elementKey++;
            _elements[_elementKey] = last;
            result = _elementKey;
          }
          break;
        case 'next':
          final next = element.nextElementSibling;
          if (next != null) {
            _elementKey++;
            _elements[_elementKey] = next;
            result = _elementKey;
          }
          break;
        case 'prev':
          final prev = element.previousElementSibling;
          if (prev != null) {
            _elementKey++;
            _elements[_elementKey] = prev;
            result = _elementKey;
          }
          break;
        case 'append':
          final htmlToAppend = methodArgs.isNotEmpty ? (methodArgs[0]?.toString() ?? '') : '';
          final fragment = parseFragment(htmlToAppend);
          element.nodes.addAll(fragment.nodes.toList());
          break;
        case 'prepend':
          final htmlToPrepend = methodArgs.isNotEmpty ? (methodArgs[0]?.toString() ?? '') : '';
          final fragment = parseFragment(htmlToPrepend);
          for (var node in fragment.nodes.toList().reversed) {
            element.insertBefore(node, element.firstChild);
          }
          break;
        case 'empty':
          element.nodes.clear();
          break;
        case 'replaceWith':
          final content = methodArgs.isNotEmpty ? methodArgs[0] : '';
          final parent = element.parent;
          if (parent != null && content != null) {
            final idx = parent.nodes.indexOf(element);
            if (idx != -1) {
              parent.nodes.removeAt(idx);
              final fragment = parseFragment(content.toString());
              parent.nodes.insertAll(idx, fragment.nodes);
            }
          }
          break;
        case 'before':
          final content = methodArgs.isNotEmpty ? methodArgs[0] : '';
          final parent = element.parent;
          if (parent != null && content != null) {
            final idx = parent.nodes.indexOf(element);
            if (idx != -1) {
              final fragment = parseFragment(content.toString());
              parent.nodes.insertAll(idx, fragment.nodes);
            }
          }
          break;
        case 'after':
          final content = methodArgs.isNotEmpty ? methodArgs[0] : '';
          final parent = element.parent;
          if (parent != null && content != null) {
            final idx = parent.nodes.indexOf(element);
            if (idx != -1) {
              final fragment = parseFragment(content.toString());
              parent.nodes.insertAll(idx + 1, fragment.nodes);
            }
          }
          break;
        case 'matches':
          final selector =
              methodArgs.isNotEmpty ? methodArgs[0].toString() : '';
          try {
            final parent = element.parent;
            if (parent != null) {
              final matches = parent.select(selector) ?? [];
              result = matches.contains(element);
            } else {
              result = false;
            }
          } catch (_) {
            result = false;
          }
          break;
        case 'clone':
          final clone = element.clone(true);
          _elementKey++;
          _elements[_elementKey] = clone;
          result = _elementKey;
          break;
        case 'siblings':
          final parent = element.parent;
          final sibs =
              parent?.children.where((c) => c != element).toList() ?? [];
          final keys = <int>[];
          for (var s in sibs) {
            _elementKey++;
            _elements[_elementKey] = s;
            keys.add(_elementKey);
          }
          result = jsonEncode(keys);
          break;
        case 'remove':
          element.remove();
          break;
        default:
          result = 'Unsupported method: $method';
      }

      return result;
    });

    runtime.evaluate(r'''
class Element {
  constructor(key) {
    this._key = key;
  }

  _call(method, args = []) {
    return sendMessage("element_call", JSON.stringify([method, this._key, args]));
  }

  text() { return this._call("text") || ""; }
  html(content) {
    if (content !== undefined) {
      this._call("empty");
      this._call("append", [content]);
      return this;
    }
    return this._call("html") || "";
  }
  outerHtml() { return this._call("outerHtml") || ""; }
  val() { return this._call("val") || ""; }
  attr(name) { return this._call("attr", [name]) || ""; }
  prop(name) { return this.attr(name); }
  data(name) { return this.attr("data-" + name) || this.attr(name); }
  trim() { return (this.text() || "").trim(); }
  hasClass(cls) { return !!this._call("hasClass", [cls]); }

  addClass(cls) { this._call("addClass", [cls]); return this; }
  removeClass(cls) { this._call("removeClass", [cls]); return this; }
  setAttr(name, value) { this._call("setAttr", [name, value]); return this; }
  removeAttr(name) { this._call("removeAttr", [name]); return this; }
  setVal(value) { this._call("setVal", [value]); return this; }

  append(html) { this._call("append", [html]); return this; }
  prepend(html) { this._call("prepend", [html]); return this; }
  replaceWith(content) { this._call("replaceWith", [content]); return this; }
  before(content) { this._call("before", [content]); return this; }
  after(content) { this._call("after", [content]); return this; }
  wrap(html) { return this; }
  unwrap() { return this; }
  empty() { this._call("empty"); return this; }
  remove() { this._call("remove"); return this; }
  clone() {
    const key = this._call("clone");
    return key ? new Element(key) : new Stub();
  }
  siblings() {
    const raw = this._call("siblings");
    const keys = raw ? JSON.parse(raw) : [];
    return new ElementCollection(keys.map(k => new Element(k)));
  }
  eq(index) { return index === 0 ? this : new Stub(); }

  children(selector) {
    const raw = this._call("children");
    const keys = raw ? JSON.parse(raw) : [];
    const col = new ElementCollection(keys.map(k => new Element(k)));
    return selector ? col.filter(selector) : col;
  }

  find(selector) {
    const raw = this._call("find", [selector]);
    const keys = raw ? JSON.parse(raw) : [];
    return new ElementCollection(keys.map(k => new Element(k)));
  }

  parent() {
    const key = this._call("parent");
    return key ? new Element(key) : new Stub();
  }

  parents() {
    return this.parent();
  }

  next() {
    const key = this._call("next");
    return key ? new Element(key) : new Stub();
  }

  prev() {
    const key = this._call("prev");
    return key ? new Element(key) : new Stub();
  }

  first() {
    const key = this._call("first");
    return key ? new Element(key) : new Stub();
  }

  last() {
    const key = this._call("last");
    return key ? new Element(key) : new Stub();
  }
}

class ElementCollection {
  constructor(elements) {
    this.elements = Array.isArray(elements) ? elements : (elements ? [elements] : []);
  }

  get length() {
    return this.elements.length;
  }

  size() {
    return this.elements.length;
  }

  text() {
    return this.elements.map(function(el) {
      if (typeof el === 'string') return el;
      if (el && typeof el.text === 'function') return el.text();
      return '';
    }).join("");
  }

  html(content) {
    if (content !== undefined) {
      this.elements.forEach(el => el && el.html && el.html(content));
      return this;
    }
    const first = this.elements[0];
    if (first && typeof first.html === 'function') return first.html();
    return "";
  }

  outerHtml() {
    const first = this.elements[0];
    if (first && typeof first.outerHtml === 'function') return first.outerHtml();
    return "";
  }

  val() {
    const first = this.elements[0];
    if (first && typeof first.val === 'function') return first.val();
    return "";
  }

  attr(name) {
    const first = this.elements[0];
    if (first && typeof first.attr === 'function') return first.attr(name);
    return "";
  }

  prop(name) {
    return this.attr(name);
  }

  data(name) {
    const first = this.elements[0];
    if (first && typeof first.data === 'function') return first.data(name);
    return "";
  }

  trim() {
    return this.text().trim();
  }

  hasClass(cls) {
    const first = this.elements[0];
    if (first && typeof first.hasClass === 'function') return first.hasClass(cls);
    return false;
  }

  each(fn) {
    for (let i = 0; i < this.elements.length; i++) {
      const el = this.elements[i];
      if (fn.call(el, i, el) === false) break;
    }
    return this;
  }

  map(fn) {
    const mapped = [];
    for (let i = 0; i < this.elements.length; i++) {
      const el = this.elements[i];
      const res = fn.call(el, i, el);
      if (res !== null && res !== undefined) {
        if (Array.isArray(res)) {
          mapped.push(...res);
        } else {
          mapped.push(res);
        }
      }
    }
    return new ElementCollection(mapped);
  }

  filter(fn) {
    if (typeof fn === "string") {
      return new ElementCollection(this.elements.filter(function (el) {
        try {
          return !!(el && el._call && el._call("matches", [fn]));
        } catch (_) {
          return false;
        }
      }));
    }
    return new ElementCollection(this.elements.filter(function (el, i) {
      try {
        return fn.call(el, i, el);
      } catch (_) {
        return false;
      }
    }));
  }

  addClass(cls) {
    this.elements.forEach(el => el && el.addClass && el.addClass(cls));
    return this;
  }

  removeClass(cls) {
    this.elements.forEach(el => el && el.removeClass && el.removeClass(cls));
    return this;
  }

  setAttr(name, value) {
    this.elements.forEach(el => el && el.setAttr && el.setAttr(name, value));
    return this;
  }

  removeAttr(name) {
    this.elements.forEach(el => el && el.removeAttr && el.removeAttr(name));
    return this;
  }

  setVal(value) {
    this.elements.forEach(el => el && el.setVal && el.setVal(value));
    return this;
  }

  append(html) {
    this.elements.forEach(el => el && el.append && el.append(html));
    return this;
  }

  prepend(html) {
    this.elements.forEach(el => el && el.prepend && el.prepend(html));
    return this;
  }

  replaceWith(content) {
    this.elements.forEach(el => el && el.replaceWith && el.replaceWith(content));
    return this;
  }

  before(content) {
    this.elements.forEach(el => el && el.before && el.before(content));
    return this;
  }

  after(content) {
    this.elements.forEach(el => el && el.after && el.after(content));
    return this;
  }

  wrap(html) {
    return this;
  }

  unwrap() {
    return this;
  }

  empty() {
    this.elements.forEach(el => el && el.empty && el.empty());
    return this;
  }

  remove(selector) {
    if (selector) {
      this.find(selector).remove();
    } else {
      this.elements.forEach(el => el && el.remove && el.remove());
    }
    return this;
  }

  clone() {
    return new ElementCollection(this.elements.map(el => el.clone()));
  }

  siblings() {
    const found = [];
    for (const el of this.elements) {
      if (el && typeof el._call === 'function') {
        try {
          const keys = JSON.parse(el._call("siblings"));
          if (Array.isArray(keys)) {
            for (const k of keys) found.push(new Element(k));
          }
        } catch (_) {}
      }
    }
    return new ElementCollection(found);
  }

  contents() {
    return this.children();
  }

  not(selector) {
    if (typeof selector === "string") {
      return new ElementCollection(this.elements.filter(el => {
        try {
          return !(el && el._call && el._call("matches", [selector]));
        } catch (_) {
          return true;
        }
      }));
    } else if (typeof selector === "function") {
      return new ElementCollection(this.elements.filter((el, i) => !selector.call(el, i, el)));
    }
    return this;
  }

  is(selector) {
    if (typeof selector === "string") {
      return this.elements.some(el => {
        try {
          return !!(el && el._call && el._call("matches", [selector]));
        } catch (_) {
          return false;
        }
      });
    } else if (typeof selector === "function") {
      return this.elements.some((el, i) => !!selector.call(el, i, el));
    }
    return false;
  }

  find(selector) {
    const found = [];
    const seen = new Set();
    for (const el of this.elements) {
      if (el && typeof el._call === 'function') {
        try {
          const raw = el._call("find", [selector]);
          const keys = raw ? JSON.parse(raw) : [];
          if (Array.isArray(keys)) {
            for (const k of keys) {
              if (!seen.has(k)) {
                seen.add(k);
                found.push(new Element(k));
              }
            }
          }
        } catch (_) {}
      }
    }
    return new ElementCollection(found);
  }

  children(selector) {
    const children = [];
    for (const el of this.elements) {
      if (el && typeof el._call === 'function') {
        try {
          const raw = el._call("children");
          const keys = raw ? JSON.parse(raw) : [];
          if (Array.isArray(keys)) {
            for (const k of keys) children.push(new Element(k));
          }
        } catch (_) {}
      }
    }
    const col = new ElementCollection(children);
    return selector ? col.filter(selector) : col;
  }

  parent() {
    const parents = [];
    for (const el of this.elements) {
      if (el && typeof el._call === 'function') {
        try {
          const key = el._call("parent");
          if (key) parents.push(new Element(key));
        } catch (_) {}
      }
    }
    return new ElementCollection(parents);
  }

  parents() {
    return this.parent();
  }

  next() {
    const nextEls = [];
    for (const el of this.elements) {
      if (el && typeof el._call === 'function') {
        try {
          const key = el._call("next");
          if (key) nextEls.push(new Element(key));
        } catch (_) {}
      }
    }
    return new ElementCollection(nextEls);
  }

  prev() {
    const prevEls = [];
    for (const el of this.elements) {
      if (el && typeof el._call === 'function') {
        try {
          const key = el._call("prev");
          if (key) prevEls.push(new Element(key));
        } catch (_) {}
      }
    }
    return new ElementCollection(prevEls);
  }

  first() {
    return this.eq(0);
  }

  last() {
    return this.eq(-1);
  }

  eq(index) {
    const idx = +index;
    if (isNaN(idx)) return new ElementCollection([]);
    const actual = idx < 0 ? this.elements.length + idx : idx;
    if (actual < 0 || actual >= this.elements.length) {
      return new ElementCollection([]);
    }
    return new ElementCollection([this.elements[actual]]);
  }

  get(index) {
    if (index === undefined || index === null) {
      return this.elements.slice();
    }
    const idx = +index;
    if (isNaN(idx)) return undefined;
    const actual = idx < 0 ? this.elements.length + idx : idx;
    return this.elements[actual];
  }

  toArray() {
    return this.elements.slice();
  }

  [Symbol.iterator]() {
    return this.elements[Symbol.iterator]();
  }
}

class Stub {
  text() { return ""; }
  html() { return ""; }
  outerHtml() { return ""; }
  val() { return ""; }
  attr(name) { return ""; }
  prop(name) { return ""; }
  data(name) { return ""; }
  trim() { return ""; }
  hasClass(cls) { return false; }
  replaceWith(content) { return this; }
  before(content) { return this; }
  after(content) { return this; }
  append(content) { return this; }
  prepend(content) { return this; }
  empty() { return this; }
  remove() { return this; }
  wrap(html) { return this; }
  unwrap() { return this; }
  addClass(cls) { return this; }
  removeClass(cls) { return this; }
  setAttr(name, value) { return this; }
  removeAttr(name) { return this; }
  setVal(value) { return this; }
  find(selector) { return new ElementCollection([]); }
  children(selector) { return new ElementCollection([]); }
  parent() { return this; }
  parents() { return this; }
  next() { return this; }
  prev() { return this; }
  siblings() { return new ElementCollection([]); }
  first() { return this; }
  last() { return this; }
  eq(index) { return this; }
  each(fn) { return this; }
  map(fn) { return this; }
  filter(fn) { return this; }
  not(selector) { return this; }
  is(selector) { return false; }
  contents() { return new ElementCollection([]); }
  clone() { return this; }
  toArray() { return []; }
  get length() { return 0; }
  [Symbol.iterator]() { return [][Symbol.iterator](); }
}

function load(html) {
  const rootKey = sendMessage("load", JSON.stringify([html]));
  const root = new Element(rootKey);

  const $ = function(input, context) {
    if (!input) {
      return new ElementCollection([]);
    }
    if (input instanceof ElementCollection) {
      return input;
    }
    if (input instanceof Element) {
      return new ElementCollection([input]);
    }
    if (Array.isArray(input)) {
      return new ElementCollection(
        input.map(x => (x instanceof Element ? x : (x && x._key ? new Element(x._key) : x)))
      );
    }
    if (typeof input === "string") {
      const trimmed = input.trim();
      if (trimmed.startsWith("<") && trimmed.endsWith(">")) {
        try {
          const fragKey = sendMessage("load", JSON.stringify([trimmed]));
          return new Element(fragKey).children();
        } catch (_) {
          return new ElementCollection([]);
        }
      }
      const ctx = context ? $(context) : root;
      return ctx.find(input);
    }
    if (input && input._key) {
      return new ElementCollection([new Element(input._key)]);
    }
    return new ElementCollection([]);
  };

  $.html = function(input) {
    if (input) {
      return $(input).html();
    }
    return root.html();
  };
  $.text = function(input) {
    if (input) {
      return $(input).text();
    }
    return root.text();
  };
  $.root = root;
  $.Element = Element;
  $.Collection = ElementCollection;

  return $;
}
  ''');
  }

  void dispose() {
    _elements.clear();
    _elementKey = 0;
  }
}
