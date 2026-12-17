#include "traceshield/renderer/clean_content_renderer_client.h"

#include <string>
#include <string_view>
#include <utility>

#include "base/functional/bind.h"
#include "base/json/json_writer.h"
#include "base/memory/weak_ptr.h"
#include "base/time/time.h"
#include "base/values.h"
#include "components/printing/renderer/print_render_frame_helper.h"
#include "content/public/common/isolated_world_ids.h"
#include "content/public/renderer/chrome_object_extensions_utils.h"
#include "content/public/renderer/render_frame.h"
#include "content/public/renderer/render_frame_observer.h"
#include "content/public/renderer/render_frame_observer_tracker.h"
#include "mojo/public/cpp/bindings/associated_receiver.h"
#include "net/http/http_connection_info.h"
#include "third_party/blink/public/common/associated_interfaces/associated_interface_registry.h"
#include "third_party/blink/public/platform/web_string.h"
#include "third_party/blink/public/platform/web_url_response.h"
#include "third_party/blink/public/web/web_document.h"
#include "third_party/blink/public/web/web_document_loader.h"
#include "third_party/blink/public/web/web_element.h"
#include "third_party/blink/public/web/web_local_frame.h"
#include "third_party/blink/public/web/web_navigation_type.h"
#include "third_party/blink/public/web/web_performance_timings.h"
#include "third_party/blink/public/web/web_script_source.h"
#include "traceshield/common/clean_adblock.mojom.h"
#include "url/gurl.h"
#include "v8/include/v8-context.h"
#include "v8/include/v8-function.h"
#include "v8/include/v8-isolate.h"
#include "v8/include/v8-microtask-queue.h"
#include "v8/include/v8-object.h"
#include "v8/include/v8-primitive.h"

namespace clean_engine {

namespace {

constexpr int32_t kCleanProceduralIsolatedWorldId =
    content::ISOLATED_WORLD_ID_CONTENT_END + 1;

constexpr std::string_view GetNavigationTypeName(
    blink::WebNavigationType nav_type) {
  switch (nav_type) {
    case blink::kWebNavigationTypeLinkClicked:
      return "LinkClicked";
    case blink::kWebNavigationTypeFormSubmitted:
      return "FormSubmitted";
    case blink::kWebNavigationTypeBackForward:
    case blink::kWebNavigationTypeRestore:
      return "BackForward";
    case blink::kWebNavigationTypeReload:
      return "Reload";
    case blink::kWebNavigationTypeFormResubmittedBackForward:
    case blink::kWebNavigationTypeFormResubmittedReload:
      return "Resubmitted";
    case blink::kWebNavigationTypeOther:
      return "Other";
  }
  return "Other";
}

int GetCSITransitionType(blink::WebNavigationType nav_type) {
  switch (nav_type) {
    case blink::kWebNavigationTypeLinkClicked:
    case blink::kWebNavigationTypeFormSubmitted:
    case blink::kWebNavigationTypeFormResubmittedBackForward:
    case blink::kWebNavigationTypeFormResubmittedReload:
      return 0;
    case blink::kWebNavigationTypeBackForward:
    case blink::kWebNavigationTypeRestore:
      return 6;
    case blink::kWebNavigationTypeReload:
      return 16;
    case blink::kWebNavigationTypeOther:
      return 15;
  }
  return 15;
}

void ChromeLoadTimesCallback(const v8::FunctionCallbackInfo<v8::Value>& info) {
  v8::Isolate* isolate = info.GetIsolate();
  blink::WebLocalFrame* frame = blink::WebLocalFrame::FrameForCurrentContext();
  if (!frame) {
    info.GetReturnValue().Set(v8::Null(isolate));
    return;
  }
  blink::WebDocumentLoader* document_loader = frame->GetDocumentLoader();
  if (!document_loader) {
    info.GetReturnValue().Set(v8::Null(isolate));
    return;
  }
  const blink::WebURLResponse& response = document_loader->GetWebResponse();
  blink::WebPerformanceTimings timings = frame->PerformanceTimings();

  const double request_time = timings.ToEpochTime().InSecondsF();
  const double start_load_time = request_time;
  const double commit_load_time =
      timings.ToEpochTime(timings.response_start).InSecondsF();
  const double finish_document_load_time =
      timings.ToEpochTime(timings.dom_content_loaded_event_end).InSecondsF();
  const double finish_load_time =
      timings.ToEpochTime(timings.load_event_end).InSecondsF();
  const double first_paint_time =
      timings.ToEpochTime(timings.first_paint).InSecondsF();
  const std::string_view nav_type =
      GetNavigationTypeName(document_loader->GetNavigationType());
  const bool was_spdy = response.WasFetchedViaSPDY();
  const bool was_alpn = response.WasAlpnNegotiated();
  const std::string alpn_proto = response.AlpnNegotiatedProtocol().Utf8();
  const bool was_alt_proto = response.WasAlternateProtocolAvailable();
  const std::string_view conn_info =
      net::HttpConnectionInfoToString(response.ConnectionInfo());

  v8::Local<v8::Context> ctx = isolate->GetCurrentContext();
  v8::Local<v8::Object> obj = v8::Object::New(isolate);
  auto set = [&](std::string_view key, v8::Local<v8::Value> val) {
    v8::Local<v8::String> k;
    if (v8::String::NewFromUtf8(isolate, key.data(),
                                v8::NewStringType::kInternalized, key.size())
            .ToLocal(&k)) {
      obj->CreateDataProperty(ctx, k, val).FromMaybe(false);
    }
  };
  auto v8_str = [&](std::string_view s) {
    return v8::String::NewFromUtf8(isolate, s.data(), v8::NewStringType::kNormal,
                                   s.size())
        .ToLocalChecked();
  };

  set("requestTime", v8::Number::New(isolate, request_time));
  set("startLoadTime", v8::Number::New(isolate, start_load_time));
  set("commitLoadTime", v8::Number::New(isolate, commit_load_time));
  set("finishDocumentLoadTime",
      v8::Number::New(isolate, finish_document_load_time));
  set("finishLoadTime", v8::Number::New(isolate, finish_load_time));
  set("firstPaintTime", v8::Number::New(isolate, first_paint_time));
  set("firstPaintAfterLoadTime", v8::Number::New(isolate, 0.0));
  set("navigationType", v8_str(nav_type));
  set("wasFetchedViaSpdy", v8::Boolean::New(isolate, was_spdy));
  set("wasNpnNegotiated", v8::Boolean::New(isolate, was_alpn));
  set("npnNegotiatedProtocol", v8_str(alpn_proto));
  set("wasAlternateProtocolAvailable", v8::Boolean::New(isolate, was_alt_proto));
  set("connectionInfo", v8_str(conn_info));
  info.GetReturnValue().Set(obj);
}

void ChromeCSICallback(const v8::FunctionCallbackInfo<v8::Value>& info) {
  v8::Isolate* isolate = info.GetIsolate();
  blink::WebLocalFrame* frame = blink::WebLocalFrame::FrameForCurrentContext();
  if (!frame) {
    info.GetReturnValue().Set(v8::Null(isolate));
    return;
  }
  blink::WebDocumentLoader* document_loader = frame->GetDocumentLoader();
  if (!document_loader) {
    info.GetReturnValue().Set(v8::Null(isolate));
    return;
  }
  blink::WebPerformanceTimings timings = frame->PerformanceTimings();
  const int64_t start = timings.ToEpochTime().InMilliseconds();
  const int64_t onload =
      timings.ToEpochTime(timings.dom_content_loaded_event_end)
          .InMilliseconds();
  const int tran = GetCSITransitionType(document_loader->GetNavigationType());

  v8::Local<v8::Context> ctx = isolate->GetCurrentContext();
  v8::Local<v8::Object> obj = v8::Object::New(isolate);
  auto set_num = [&](std::string_view key, double val) {
    v8::Local<v8::String> k;
    if (v8::String::NewFromUtf8(isolate, key.data(),
                                v8::NewStringType::kInternalized, key.size())
            .ToLocal(&k)) {
      obj->CreateDataProperty(ctx, k, v8::Number::New(isolate, val))
          .FromMaybe(false);
    }
  };
  set_num("startE", static_cast<double>(start));
  set_num("onloadT", static_cast<double>(onload));
  set_num("pageT", timings.now);
  set_num("tran", static_cast<double>(tran));
  info.GetReturnValue().Set(obj);
}

// Installs standard Chromium `window.chrome` (`loadTimes()` and `csi()`) in the
// MAIN world using native V8 functions backed by local Blink performance
// timings, matching desktop Chromium/Chrome without any Google services.
void InstallWindowChromeBindings(v8::Local<v8::Context> context) {
  if (context.IsEmpty()) {
    return;
  }
  v8::Isolate* isolate = v8::Isolate::GetCurrent();
  if (!isolate) {
    return;
  }
  v8::HandleScope handle_scope(isolate);
  v8::MicrotasksScope microtasks_scope(
      isolate, context->GetMicrotaskQueue(),
      v8::MicrotasksScope::kDoNotRunMicrotasks);
  v8::Context::Scope context_scope(context);

  v8::Local<v8::Object> chrome =
      content::GetOrCreateChromeObject(isolate, context);
  v8::Local<v8::Function> load_times_fn;
  if (v8::Function::New(context, &ChromeLoadTimesCallback)
          .ToLocal(&load_times_fn)) {
    chrome
        ->Set(context, v8::String::NewFromUtf8Literal(isolate, "loadTimes"),
              load_times_fn)
        .FromMaybe(false);
  }
  v8::Local<v8::Function> csi_fn;
  if (v8::Function::New(context, &ChromeCSICallback).ToLocal(&csi_fn)) {
    chrome
        ->Set(context, v8::String::NewFromUtf8Literal(isolate, "csi"), csi_fn)
        .FromMaybe(false);
  }
}

// Builds a self-contained isolated-world script that evaluates adblock-rust
// procedural cosmetic filters (`:has-text`, `:upward`, `:matches-path`,
// `:matches-attr`, `:matches-css`, `:min-text-length`, `:xpath`, and actions
// `hide`/`remove`/`style`/`remove-attr`/`remove-class`) dynamically via a
// rAF-debounced MutationObserver.
std::string BuildProceduralRunnerScript(const std::string& procedural_json) {
  // Encode procedural_json as a JS string literal and parse via JSON.parse()
  // so malformed or unexpected content can never break out into executable JS.
  std::string quoted_json;
  if (!base::JSONWriter::Write(base::Value(procedural_json), &quoted_json)) {
    return {};
  }
  std::string js;
  js.reserve(quoted_json.size() + 3900);
  js.append(R"JS((() => {
  let rules;
  try {
    rules = JSON.parse()JS");
  js.append(quoted_json);
  js.append(R"JS();
  } catch (e) {
    return;
  }
  if (!Array.isArray(rules) || rules.length === 0) return;

  function toMatcher(arg) {
    if (typeof arg !== 'string') return () => false;
    if (arg.length >= 2 && arg[0] === '/') {
      const last = arg.lastIndexOf('/');
      if (last > 0) {
        try {
          // Strip stateful g/y flags so repeated re.test() calls never skip.
          const flags = arg.slice(last + 1).replace(/[gy]/g, '');
          const re = new RegExp(arg.slice(1, last), flags);
          return (s) => re.test(s);
        } catch (e) {}
      }
    }
    return (s) => s.includes(arg);
  }

  function applyOp(nodes, op) {
    const out = [];
    const seen = new Set();
    const push = (el) => {
      if (el && el.nodeType === 1 && !seen.has(el)) {
        seen.add(el);
        out.push(el);
      }
    };
    const type = op.type;
    const arg = op.arg;
    if (type === 'css-selector') {
      for (const n of nodes) {
        try {
          if (n === document) {
            for (const m of document.querySelectorAll(arg)) push(m);
          } else {
            for (const m of n.querySelectorAll(arg)) push(m);
          }
        } catch (e) {}
      }
    } else if (type === 'has-text') {
      const match = toMatcher(arg);
      for (const n of nodes) {
        if (n !== document && match(n.textContent || '')) push(n);
      }
    } else if (type === 'upward') {
      const steps = /^\d+$/.test(arg) ? parseInt(arg, 10) : 0;
      for (const n of nodes) {
        if (n === document) continue;
        if (steps > 0) {
          let cur = n;
          for (let i = 0; i < steps && cur; i++) cur = cur.parentElement;
          push(cur);
        } else {
          try {
            let cur = n.parentElement;
            while (cur) {
              if (cur.matches(arg)) { push(cur); break; }
              cur = cur.parentElement;
            }
          } catch (e) {}
        }
      }
    } else if (type === 'matches-path') {
      const path = location.pathname + location.search;
      const match = toMatcher(arg);
      if (match(path)) {
        for (const n of nodes) out.push(n);
      }
    } else if (type === 'min-text-length') {
      const min = parseInt(arg, 10) || 0;
      for (const n of nodes) {
        if (n !== document && (n.textContent || '').trim().length >= min) push(n);
      }
    } else if (type === 'matches-attr') {
      const eq = arg.indexOf('=');
      const nameMatcher = toMatcher(eq >= 0 ? arg.slice(0, eq) : arg);
      const valMatcher = eq >= 0 ? toMatcher(arg.slice(eq + 1)) : null;
      for (const n of nodes) {
        if (n === document || !n.attributes) continue;
        for (const attr of n.attributes) {
          if (nameMatcher(attr.name) && (!valMatcher || valMatcher(attr.value))) {
            push(n);
            break;
          }
        }
      }
    } else if (type === 'matches-css' || type === 'matches-css-before' || type === 'matches-css-after') {
      const pseudo = type === 'matches-css-before' ? '::before' : (type === 'matches-css-after' ? '::after' : null);
      const colon = arg.indexOf(':');
      if (colon > 0) {
        const prop = arg.slice(0, colon).trim();
        const valMatcher = toMatcher(arg.slice(colon + 1).trim());
        for (const n of nodes) {
          if (n === document) continue;
          try {
            const val = getComputedStyle(n, pseudo).getPropertyValue(prop);
            if (valMatcher(val)) push(n);
          } catch (e) {}
        }
      }
    } else if (type === 'xpath') {
      for (const n of nodes) {
        try {
          const snap = document.evaluate(arg, n, null, XPathResult.ORDERED_NODE_SNAPSHOT_TYPE, null);
          for (let i = 0; i < snap.snapshotLength; i++) push(snap.snapshotItem(i));
        } catch (e) {}
      }
    }
    return out;
  }

  const styledMarker = new WeakMap();
  function applyAction(el, action) {
    try {
      if (!action) {
        if (el.style.display !== 'none') {
          el.style.setProperty('display', 'none', 'important');
        }
        return;
      }
      if (action.type === 'remove') {
        el.remove();
      } else if (action.type === 'style' && action.arg) {
        let applied = styledMarker.get(el);
        if (!applied) {
          applied = new Set();
          styledMarker.set(el, applied);
        }
        if (!applied.has(action.arg)) {
          applied.add(action.arg);
          el.style.cssText += ';' + action.arg;
        }
      } else if (action.type === 'remove-attr' && action.arg) {
        el.removeAttribute(action.arg);
      } else if (action.type === 'remove-class' && action.arg) {
        for (const cls of String(action.arg).trim().split(/\s+/)) {
          if (cls) el.classList.remove(cls);
        }
      }
    } catch (e) {}
  }

  let mo = null;
  const root = document.documentElement || document;
  function observe() {
    if (mo) {
      mo.observe(root, { childList: true, subtree: true });
    }
  }

  function runAll() {
    if (mo) mo.disconnect();
    try {
      for (const rule of rules) {
        if (!rule || !Array.isArray(rule.selector)) continue;
        let nodes = [document];
        for (const op of rule.selector) {
          nodes = applyOp(nodes, op);
          if (nodes.length === 0) break;
        }
        for (const el of nodes) {
          if (el !== document) applyAction(el, rule.action || null);
        }
      }
    } finally {
      observe();
    }
  }

  let scheduled = false;
  function scheduleRun() {
    if (scheduled) return;
    scheduled = true;
    requestAnimationFrame(() => {
      scheduled = false;
      runAll();
    });
  }

  mo = new MutationObserver(scheduleRun);
  if (document.readyState === 'loading') {
    document.addEventListener('DOMContentLoaded', scheduleRun, { once: true });
  } else {
    scheduleRun();
  }
  observe();
})();
)JS");
  return js;
}

class CleanAdblockFrameObserver
    : public content::RenderFrameObserver,
      public content::RenderFrameObserverTracker<CleanAdblockFrameObserver>,
      public mojom::CleanAdblockRenderer {
 public:
  explicit CleanAdblockFrameObserver(content::RenderFrame* render_frame)
      : content::RenderFrameObserver(render_frame),
        content::RenderFrameObserverTracker<CleanAdblockFrameObserver>(
            render_frame) {
    render_frame->GetAssociatedInterfaceRegistry()
        ->AddInterface<mojom::CleanAdblockRenderer>(base::BindRepeating(
            &CleanAdblockFrameObserver::BindReceiver,
            weak_factory_.GetWeakPtr()));
  }

  ~CleanAdblockFrameObserver() override = default;

  // mojom::CleanAdblockRenderer:
  void SetPageResources(const std::string& url,
                        const std::string& hide_css,
                        const std::string& injected_script,
                        const std::string& procedural_json) override {
    pending_url_ = GURL(url);
    pending_hide_css_ = hide_css;
    pending_injected_script_ = injected_script;
    pending_procedural_json_ = procedural_json;
    applied_for_current_doc_ = false;
  }

  void ApplyAtDocumentStart() {
    if (applied_for_current_doc_) {
      return;
    }
    blink::WebLocalFrame* web_frame = render_frame()->GetWebFrame();
    if (!web_frame) {
      return;
    }
    GURL doc_url = web_frame->GetDocument().Url();
    if (!doc_url.SchemeIsHTTPOrHTTPS()) {
      return;
    }
    // Verify the cached resources belong to this exact origin before injecting.
    if (!pending_url_.is_valid() ||
        pending_url_.DeprecatedGetOriginAsURL() !=
            doc_url.DeprecatedGetOriginAsURL()) {
      return;
    }

    applied_for_current_doc_ = true;

    // Move pending payloads to local variables so neither stale-resource
    // re-application nor synchronous frame teardown during ExecuteScript can
    // read freed member storage.
    std::string hide_css = std::move(pending_hide_css_);
    std::string injected_script = std::move(pending_injected_script_);
    std::string procedural_json = std::move(pending_procedural_json_);
    pending_url_ = GURL();
    pending_hide_css_.clear();
    pending_injected_script_.clear();
    pending_procedural_json_.clear();

    // 1. Insert validated cosmetic stylesheet directly into Blink (one rule per
    //    line, zero FOUC, zero DOM <style> element).
    if (!hide_css.empty()) {
      web_frame->GetDocument().InsertStyleSheet(
          blink::WebString::FromUtf8(hide_css));
    }

    // 2. Execute adblock-rust scriptlets (wrapped with `scriptletGlobals`) in
    //    the page's MAIN world before any page <script> runs. MAIN-world JS
    //    can synchronously detach/destroy this frame, so guard with WeakPtr.
    base::WeakPtr<CleanAdblockFrameObserver> weak_self =
        weak_factory_.GetWeakPtr();
    if (!injected_script.empty()) {
      web_frame->ExecuteScript(blink::WebScriptSource(
          blink::WebString::FromUtf8(injected_script)));
      if (!weak_self) {
        return;
      }
      web_frame = render_frame() ? render_frame()->GetWebFrame() : nullptr;
      if (!web_frame) {
        return;
      }
    }

    // 3. Install isolated-world MutationObserver for procedural cosmetic rules
    //    (`:has-text`, `:upward`, `:remove`, etc.) on dynamic SPA feeds.
    if (!procedural_json.empty()) {
      std::string runner = BuildProceduralRunnerScript(procedural_json);
      if (!runner.empty()) {
        web_frame->ExecuteScriptInIsolatedWorld(
            kCleanProceduralIsolatedWorldId,
            blink::WebScriptSource(blink::WebString::FromUtf8(runner)),
            blink::BackForwardCacheAware::kAllow);
      }
    }
  }

  // content::RenderFrameObserver:
  void DidCreateScriptContext(v8::Local<v8::Context> context,
                              int32_t world_id) override {
    if (world_id == content::ISOLATED_WORLD_ID_GLOBAL) {
      InstallWindowChromeBindings(context);
    }
  }

  void DidCommitProvisionalLoad(ui::PageTransition transition) override {
    applied_for_current_doc_ = false;
  }

  void OnDestruct() override {
    if (render_frame() && render_frame()->GetAssociatedInterfaceRegistry()) {
      render_frame()->GetAssociatedInterfaceRegistry()->RemoveInterface(
          mojom::CleanAdblockRenderer::Name_);
    }
    delete this;
  }

 private:
  void BindReceiver(
      mojo::PendingAssociatedReceiver<mojom::CleanAdblockRenderer> receiver) {
    receiver_.reset();
    receiver_.Bind(std::move(receiver));
  }

  mojo::AssociatedReceiver<mojom::CleanAdblockRenderer> receiver_{this};
  GURL pending_url_;
  std::string pending_hide_css_;
  std::string pending_injected_script_;
  std::string pending_procedural_json_;
  bool applied_for_current_doc_ = false;
  base::WeakPtrFactory<CleanAdblockFrameObserver> weak_factory_{this};
};

class CleanPrintRenderFrameHelperDelegate
    : public printing::PrintRenderFrameHelper::Delegate {
 public:
  CleanPrintRenderFrameHelperDelegate() = default;
  CleanPrintRenderFrameHelperDelegate(
      const CleanPrintRenderFrameHelperDelegate&) = delete;
  CleanPrintRenderFrameHelperDelegate& operator=(
      const CleanPrintRenderFrameHelperDelegate&) = delete;
  ~CleanPrintRenderFrameHelperDelegate() override = default;

 private:
  bool IsPrintPreviewEnabled() override { return false; }
  bool ShouldGenerateTaggedPDF() override { return true; }
  bool OverridePrint(blink::WebLocalFrame* frame) override { return false; }
  blink::WebElement GetPdfElement(blink::WebLocalFrame* frame) override {
    return blink::WebElement();
  }
};

}  // namespace

CleanContentRendererClient::CleanContentRendererClient() = default;
CleanContentRendererClient::~CleanContentRendererClient() = default;

void CleanContentRendererClient::RenderFrameCreated(
    content::RenderFrame* render_frame) {
  new CleanAdblockFrameObserver(render_frame);
  new printing::PrintRenderFrameHelper(
      render_frame, std::make_unique<CleanPrintRenderFrameHelperDelegate>());
}

void CleanContentRendererClient::RunScriptsAtDocumentStart(
    content::RenderFrame* render_frame) {
  if (auto* observer = CleanAdblockFrameObserver::Get(render_frame)) {
    observer->ApplyAtDocumentStart();
  }
}

}  // namespace clean_engine
