import 'package:flutter_qjs/flutter_qjs.dart';

class JsPolyfills {
  late JavascriptRuntime runtime;
  JsPolyfills(this.runtime);

  void init() {
    runtime.evaluate('''
globalThis.global = globalThis;
globalThis.window = globalThis;
globalThis.self = globalThis;

if (typeof btoa === 'undefined') {
  globalThis.btoa = function(str) {
    var chars = 'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/=';
    var encoded = '';
    var c1, c2, c3, e1, e2, e3, e4;
    for (var i = 0; i < str.length;) {
      c1 = str.charCodeAt(i++);
      c2 = str.charCodeAt(i++);
      c3 = str.charCodeAt(i++);
      e1 = c1 >> 2;
      e2 = ((c1 & 3) << 4) | (c2 >> 4);
      e3 = ((c2 & 15) << 2) | (c3 >> 6);
      e4 = c3 & 63;
      if (isNaN(c2)) { e3 = e4 = 64; }
      else if (isNaN(c3)) { e4 = 64; }
      encoded += chars.charAt(e1) + chars.charAt(e2) + chars.charAt(e3) + chars.charAt(e4);
    }
    return encoded;
  };
}

if (typeof atob === 'undefined') {
  globalThis.atob = function(input) {
    var chars = 'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/=';
    var str = String(input).replace(/=+\$/, '');
    var output = '';
    for (var bc = 0, bs = 0, buffer, idx = 0; buffer = str.charAt(idx++); ~buffer && (bs = bc % 4 ? bs * 64 + buffer : buffer, bc++ % 4) ? output += String.fromCharCode(255 & bs >> (-2 * bc & 6)) : 0) {
      buffer = chars.indexOf(buffer);
    }
    return output;
  };
}

if (typeof TextEncoder === 'undefined') {
  globalThis.TextEncoder = class TextEncoder {
    encode(str) {
      var arr = [];
      str = String(str ?? "");
      for (var i = 0; i < str.length; i++) {
        var cp = str.codePointAt(i);
        if (cp > 0xffff) i++;
        if (cp < 0x80) {
          arr.push(cp);
        } else if (cp < 0x800) {
          arr.push((cp >> 6) | 0xc0, (cp & 0x3f) | 0x80);
        } else if (cp < 0x10000) {
          arr.push((cp >> 12) | 0xe0, ((cp >> 6) & 0x3f) | 0x80, (cp & 0x3f) | 0x80);
        } else {
          arr.push(
            (cp >> 18) | 0xf0,
            ((cp >> 12) & 0x3f) | 0x80,
            ((cp >> 6) & 0x3f) | 0x80,
            (cp & 0x3f) | 0x80
          );
        }
      }
      return new Uint8Array(arr);
    }
  };
}

if (typeof TextDecoder === 'undefined') {
  globalThis.TextDecoder = class TextDecoder {
    decode(arr) {
      if (!arr) return "";
      var out = "";
      var i = 0;
      var len = arr.length;
      while (i < len) {
        var c = arr[i++];
        if (c < 128) {
          out += String.fromCharCode(c);
        } else if (c > 191 && c < 224) {
          out += String.fromCharCode(((c & 31) << 6) | (arr[i++] & 63));
        } else if (c > 223 && c < 240) {
          out += String.fromCharCode(((c & 15) << 12) | ((arr[i++] & 63) << 6) | (arr[i++] & 63));
        } else {
          var cp = ((c & 7) << 18) | ((arr[i++] & 63) << 12) | ((arr[i++] & 63) << 6) | (arr[i++] & 63);
          out += String.fromCodePoint(cp);
        }
      }
      return out;
    }
  };
}

function FormData() {
  this._data = [];
  this.params = {};
}
FormData.prototype.append = function(k, v) {
  this._data.push([k, v]);
  this.params[k] = v;
};
FormData.prototype.get = function(k) {
  return this.params.hasOwnProperty(k) ? this.params[k] : null;
};
FormData.prototype.toString = function() {
  return this._data.map(function(kv) {
    return encodeURIComponent(kv[0]) + "=" + encodeURIComponent(kv[1]);
  }).join("&");
};
FormData.prototype.toJSON = function() {
  return {
    _formData: true,
    fields: this.params
  };
};
globalThis.FormData = FormData;

function URLSearchParams(init) {
  this._entries = [];
  if (typeof init === "string") {
    var trimmed = init.replace(/^\\?/, "");
    if (trimmed) {
      trimmed.split("&").forEach(function(p) {
        if (!p) return;
        var eq = p.indexOf("=");
        var k = eq === -1 ? p : p.slice(0, eq);
        var v = eq === -1 ? "" : p.slice(eq + 1);
        this._entries.push([
          decodeURIComponent(k.replace(/\\+/g, " ")),
          decodeURIComponent(v.replace(/\\+/g, " "))
        ]);
      }.bind(this));
    }
  } else if (Array.isArray(init)) {
    init.forEach(function(pair) {
      if (pair && pair.length >= 2) {
        this._entries.push([String(pair[0]), String(pair[1])]);
      }
    }.bind(this));
  } else if (init && typeof init === "object") {
    for (var key in init) {
      if (init.hasOwnProperty(key) && init[key] !== undefined && init[key] !== null) {
        this._entries.push([String(key), String(init[key])]);
      }
    }
  }
}
URLSearchParams.prototype.append = function(k, v) {
  this._entries.push([String(k), String(v)]);
};
URLSearchParams.prototype.get = function(k) {
  var key = String(k);
  for (var i = 0; i < this._entries.length; i++) {
    if (this._entries[i][0] === key) return this._entries[i][1];
  }
  return null;
};
URLSearchParams.prototype.set = function(k, v) {
  var key = String(k);
  var val = String(v);
  var replaced = false;
  var next = [];
  for (var i = 0; i < this._entries.length; i++) {
    if (this._entries[i][0] === key) {
      if (!replaced) {
        next.push([key, val]);
        replaced = true;
      }
    } else {
      next.push(this._entries[i]);
    }
  }
  if (!replaced) next.push([key, val]);
  this._entries = next;
};
URLSearchParams.prototype.delete = function(k) {
  var key = String(k);
  this._entries = this._entries.filter(function(e) { return e[0] !== key; });
};
URLSearchParams.prototype.has = function(k) {
  var key = String(k);
  return this._entries.some(function(e) { return e[0] === key; });
};
URLSearchParams.prototype.getAll = function(k) {
  var key = String(k);
  return this._entries.filter(function(e) { return e[0] === key; }).map(function(e) { return e[1]; });
};
URLSearchParams.prototype.keys = function() {
  return this._entries.map(function(e) { return e[0]; });
};
URLSearchParams.prototype.values = function() {
  return this._entries.map(function(e) { return e[1]; });
};
URLSearchParams.prototype.entries = function() {
  return this._entries.map(function(e) { return [e[0], e[1]]; });
};
URLSearchParams.prototype.forEach = function(callback, thisArg) {
  this._entries.forEach(function(e) {
    callback.call(thisArg, e[1], e[0], this);
  }.bind(this));
};
URLSearchParams.prototype.toString = function() {
  return this._entries.map(function(e) {
    return encodeURIComponent(e[0]) + "=" + encodeURIComponent(e[1]);
  }).join("&");
};
URLSearchParams.prototype.toJSON = function() {
  return this.toString();
};
globalThis.URLSearchParams = URLSearchParams;

function URL(href, base) {
  if (base && !href.match(/^https?:\\/\\//)) {
    href = base.replace(/\\/+\$/, "") + "/" + href.replace(/^\\//, "");
  }
  var m = href.match(/^(https?:)\\/\\/([^/?#]*)(.*?)(\\?[^#]*)?(#.*)?\$/);
  if (!m) {
    this.href = href;
    this.pathname = "";
    this.search = "";
    this.hash = "";
    this.host = "";
    this.hostname = "";
    this.protocol = "";
    this.origin = "";
    this.searchParams = new URLSearchParams("");
    return;
  }
  this.protocol = m[1];
  this.host = m[2];
  this.hostname = m[2].split(":")[0];
  this.pathname = m[3] || "/";
  this.search = m[4] || "";
  this.hash = m[5] || "";
  this.origin = this.protocol + "//" + this.host;
  this.href = href;
  this.searchParams = new URLSearchParams(this.search);
}
globalThis.URL = URL;

String.prototype.substringAfter = function(p) { var i = this.indexOf(p); return i === -1 ? this : this.substring(i + p.length); };
String.prototype.substringAfterLast = function(p) { return this.split(p).pop(); };
String.prototype.substringBefore = function(p) { var i = this.indexOf(p); return i === -1 ? this : this.substring(0, i); };
String.prototype.substringBeforeLast = function(p) { var i = this.lastIndexOf(p); return i === -1 ? this : this.substring(0, i); };
String.prototype.substringBetween = function(l, r) {
  var i = this.indexOf(l); if (i === -1) return "";
  var li = i + l.length; var ri = this.indexOf(r, li); if (ri === -1) return "";
  return this.substring(li, ri);
};
''');
    runtime.evaluate('''
!function(t,e){"object"==typeof exports&&"undefined"!=typeof module?module.exports.dayjs=e():"function"==typeof define&&define.amd?define(e):(t="undefined"!=typeof globalThis?globalThis:t||self).dayjs=e()}(this,(function(){"use strict";var t=1e3,e=6e4,n=36e5,r="millisecond",i="second",s="minute",u="hour",a="day",o="week",c="month",f="quarter",h="year",d="date",l="Invalid Date",\$=/^(\\d{4})[-/]?(\\d{1,2})?[-/]?(\\d{0,2})[Tt\\s]*(\\d{1,2})?:?(\\d{1,2})?:?(\\d{1,2})?[.:]?(\\d+)?\$/,y=/\\[([^\\]]+)]|Y{1,4}|M{1,4}|D{1,2}|d{1,4}|H{1,2}|h{1,2}|a|A|m{1,2}|s{1,2}|Z{1,2}|SSS/g,M={name:"en",weekdays:"Sunday_Monday_Tuesday_Wednesday_Thursday_Friday_Saturday".split("_"),months:"January_February_March_April_May_June_July_August_September_October_November_December".split("_"),ordinal:function(t){var e=["th","st","nd","rd"],n=t%100;return"["+t+(e[(n-20)%10]||e[n]||e[0])+"]"}},m=function(t,e,n){var r=String(t);return!r||r.length>=e?t:""+Array(e+1-r.length).join(n)+t},v={s:m,z:function(t){var e=-t.utcOffset(),n=Math.abs(e),r=Math.floor(n/60),i=n%60;return(e<=0?"+":"-")+m(r,2,"0")+":"+m(i,2,"0")},m:function t(e,n){if(e.date()<n.date())return-t(n,e);var r=12*(n.year()-e.year())+(n.month()-e.month()),i=e.clone().add(r,c),s=n-i<0,u=e.clone().add(r+(s?-1:1),c);return+(-(r+(n-i)/(s?i-u:u-i))||0)},a:function(t){return t<0?Math.ceil(t)||0:Math.floor(t)},p:function(t){return{M:c,y:h,w:o,d:a,D:d,h:u,m:s,s:i,ms:r,Q:f}[t]||String(t||"").toLowerCase().replace(/s\$/,"")},u:function(t){return void 0===t}},g="en",D={};D[g]=M;var p="\$isDayjsObject",S=function(t){return t instanceof _||!(!t||!t[p])},w=function t(e,n,r){var i;if(!e)return g;if("string"==typeof e){var s=e.toLowerCase();D[s]&&(i=s),n&&(D[s]=n,i=s);var u=e.split("-");if(!i&&u.length>1)return t(u[0])}else{var a=e.name;D[a]=e,i=a}return!r&&i&&(g=i),i||!r&&g},O=function(t,e){if(S(t))return t.clone();var n="object"==typeof e?e:{};return n.date=t,n.args=arguments,new _(n)},b=v;b.l=w,b.i=S,b.w=function(t,e){return O(t,{locale:e.\$L,utc:e.\$u,x:e.\$x,\$offset:e.\$offset})};var _=function(){function M(t){this.\$L=w(t.locale,null,!0),this.parse(t),this.\$x=this.\$x||t.x||{},this[p]=!0}var m=M.prototype;return m.parse=function(t){this.\$d=function(t){var e=t.date,n=t.utc;if(null===e)return new Date(NaN);if(b.u(e))return new Date;if(e instanceof Date)return new Date(e);if("string"==typeof e&&!/Z\$/i.test(e)){var r=e.match(\$);if(r){var i=r[2]-1||0,s=(r[7]||"0").substring(0,3);return n?new Date(Date.UTC(r[1],i,r[3]||1,r[4]||0,r[5]||0,r[6]||0,s)):new Date(r[1],i,r[3]||1,r[4]||0,r[5]||0,r[6]||0,s)}}return new Date(e)}(t),this.init()},m.init=function(){var t=this.\$d;this.\$y=t.getFullYear(),this.\$M=t.getMonth(),this.\$D=t.getDate(),this.\$W=t.getDay(),this.\$H=t.getHours(),this.\$m=t.getMinutes(),this.\$s=t.getSeconds(),this.\$ms=t.getMilliseconds()},m.\$utils=function(){return b},m.isValid=function(){return!(this.\$d.toString()===l)},m.isSame=function(t,e){var n=O(t);return this.startOf(e)<=n&&n<=this.endOf(e)},m.isAfter=function(t,e){return O(t)<this.startOf(e)},m.isBefore=function(t,e){return this.endOf(e)<O(t)},m.\$g=function(t,e,n){return b.u(t)?this[e]:this.set(n,t)},m.unix=function(){return Math.floor(this.valueOf()/1e3)},m.valueOf=function(){return this.\$d.getTime()},m.startOf=function(t,e){var n=this,r=!!b.u(e)||e,f=b.p(t),l=function(t,e){var i=b.w(n.\$u?Date.UTC(n.\$y,e,t):new Date(n.\$y,e,t),n);return r?i:i.endOf(a)},\$=function(t,e){return b.w(n.toDate()[t].apply(n.toDate("s"),(r?[0,0,0,0]:[23,59,59,999]).slice(e)),n)},y=this.\$W,M=this.\$M,m=this.\$D,v="set"+(this.\$u?"UTC":"");switch(f){case h:return r?l(1,0):l(31,11);case c:return r?l(1,M):l(0,M+1);case o:var g=this.\$locale().weekStart||0,D=(y<g?y+7:y)-g;return l(r?m-D:m+(6-D),M);case a:case d:return \$(v+"Hours",0);case u:return \$(v+"Minutes",1);case s:return \$(v+"Seconds",2);case i:return \$(v+"Milliseconds",3);default:return this.clone()}},m.endOf=function(t){return this.startOf(t,!1)},m.\$set=function(t,e){var n,o=b.p(t),f="set"+(this.\$u?"UTC":""),l=(n={},n[a]=f+"Date",n[d]=f+"Date",n[c]=f+"Month",n[h]=f+"FullYear",n[u]=f+"Hours",n[s]=f+"Minutes",n[i]=f+"Seconds",n[r]=f+"Milliseconds",n)[o],\$=o===a?this.\$D+(e-this.\$W):e;if(o===c||o===h){var y=this.clone().set(d,1);y.\$d[l](\$),y.init(),this.\$d=y.set(d,Math.min(this.\$D,y.daysInMonth())).\$d}else l&&this.\$d[l](\$);return this.init(),this},m.set=function(t,e){return this.clone().\$set(t,e)},m.get=function(t){return this[b.p(t)]()},m.add=function(r,f){var d,l=this;r=Number(r);var \$=b.p(f),y=function(t){var e=O(l);return b.w(e.date(e.date()+Math.round(t*r)),l)};if(\$===c)return this.set(c,this.\$M+r);if(\$===h)return this.set(h,this.\$y+r);if(\$===a)return y(1);if(\$===o)return y(7);var M=(d={},d[s]=e,d[u]=n,d[i]=t,d)[\$]||1,m=this.\$d.getTime()+r*M;return b.w(m,this)},m.subtract=function(t,e){return this.add(-1*t,e)},m.format=function(t){var e=this,n=this.\$locale();if(!this.isValid())return n.invalidDate||l;var r=t||"YYYY-MM-DDTHH:mm:ssZ",i=b.z(this),s=this.\$H,u=this.\$m,a=this.\$M,o=n.weekdays,c=n.months,f=n.meridiem,h=function(t,n,i,s){return t&&(t[n]||t(e,r))||i[n].slice(0,s)},d=function(t){return b.s(s%12||12,t,"0")},\$=f||function(t,e,n){var r=t<12?"AM":"PM";return n?r.toLowerCase():r};return r.replace(y,(function(t,r){return r||function(t){switch(t){case"YY":return String(e.\$y).slice(-2);case"YYYY":return b.s(e.\$y,4,"0");case"M":return a+1;case"MM":return b.s(a+1,2,"0");case"MMM":return h(n.monthsShort,a,c,3);case"MMMM":return h(c,a);case"D":return e.\$D;case"DD":return b.s(e.\$D,2,"0");case"d":return String(e.\$W);case"dd":return h(n.weekdaysMin,e.\$W,o,2);case"ddd":return h(n.weekdaysShort,e.\$W,o,3);case"dddd":return o[e.\$W];case"H":return String(s);case"HH":return b.s(s,2,"0");case"h":return d(1);case"hh":return d(2);case"a":return \$(s,u,!0);case"A":return \$(s,u,!1);case"m":return String(u);case"mm":return b.s(u,2,"0");case"s":return String(e.\$s);case"ss":return b.s(e.\$s,2,"0");case"SSS":return b.s(e.\$ms,3,"0");case"Z":return i}return null}(t)||i.replace(":","")}))},m.utcOffset=function(){return 15*-Math.round(this.\$d.getTimezoneOffset()/15)},m.diff=function(r,d,l){var \$,y=this,M=b.p(d),m=O(r),v=(m.utcOffset()-this.utcOffset())*e,g=this-m,D=function(){return b.m(y,m)};switch(M){case h:\$=D()/12;break;case c:\$=D();break;case f:\$=D()/3;break;case o:\$=(g-v)/6048e5;break;case a:\$=(g-v)/864e5;break;case u:\$=g/n;break;case s:\$=g/e;break;case i:\$=g/t;break;default:\$=g}return l?\$:b.a(\$)},m.daysInMonth=function(){return this.endOf(c).\$D},m.\$locale=function(){return D[this.\$L]},m.locale=function(t,e){if(!t)return this.\$L;var n=this.clone(),r=w(t,e,!0);return r&&(n.\$L=r),n},m.clone=function(){return b.w(this.\$d,this)},m.toDate=function(){return new Date(this.valueOf())},m.toJSON=function(){return this.isValid()?this.toISOString():null},m.toISOString=function(){return this.\$d.toISOString()},m.toString=function(){return this.\$d.toUTCString()},M}(),k=_.prototype;return O.prototype=k,[["\$ms",r],["\$s",i],["\$m",s],["\$H",u],["\$W",a],["\$M",c],["\$y",h],["\$D",d]].forEach((function(t){k[t[1]]=function(e){return this.\$g(e,t[0],t[1])}})),O.extend=function(t,e){return t.\$i||(t(e,_,O),t.\$i=!0),O},O.locale=w,O.isDayjs=S,O.unix=function(t){return O(1e3*t)},O.en=D[g],O.Ls=D,O.p={},O}));
globalThis.dayjs = (typeof module !== 'undefined' && module.exports && module.exports.dayjs) ? module.exports.dayjs : (typeof dayjs !== 'undefined' ? dayjs : null);
''');
  }
}
