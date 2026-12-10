#include "traceshield/renderer/clean_content_renderer_client.h"

#include <string>
#include <utility>

#include "base/functional/bind.h"
#include "content/public/common/isolated_world_ids.h"
#include "content/public/renderer/render_frame.h"
#include "content/public/renderer/render_frame_observer.h"
#include "content/public/renderer/render_frame_observer_tracker.h"
#include "mojo/public/cpp/bindings/associated_receiver.h"
#include "third_party/blink/public/common/associated_interfaces/associated_interface_registry.h"
#include "third_party/blink/public/platform/web_string.h"
#include "third_party/blink/public/web/web_document.h"
#include "third_party/blink/public/web/web_local_frame.h"
#include "third_party/blink/public/web/web_script_source.h"
#include "traceshield/common/clean_adblock.mojom.h"
#include "url/gurl.h"

namespace clean_engine {

namespace {

constexpr int32_t kCleanProceduralIsolatedWorldId =
    content::ISOLATED_WORLD_ID_CONTENT_END + 1;

// Builds a self-contained isolated-world script that evaluates adblock-rust
// procedural cosmetic filters (`:has-text`, `:upward`, `:matches-path`,
// `:matches-attr`, `:matches-css`, `:min-text-length`, `:xpath`, and actions
// `hide`/`remove`/`style`/`remove-attr`/`remove-class`) dynamically via a
// rAF-debounced MutationObserver.
std::string BuildProceduralRunnerScript(const std::string& procedural_json) {
  std::string js;
  js.reserve(procedural_json.size() + 3600);
  js.append(R"JS((() => {
  const rules = )JS");
  js.append(procedural_json);
  js.append(R"JS(;
  if (!Array.isArray(rules) || rules.length === 0) return;

  function toMatcher(arg) {
    if (typeof arg !== 'string') return () => false;
    if (arg.length >= 2 && arg[0] === '/') {
      const last = arg.lastIndexOf('/');
      if (last > 0) {
        try {
          const re = new RegExp(arg.slice(1, last), arg.slice(last + 1));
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

  function applyAction(el, action) {
    if (!action) {
      if (el.style.display !== 'none') {
        el.style.setProperty('display', 'none', 'important');
      }
      return;
    }
    if (action.type === 'remove') {
      el.remove();
    } else if (action.type === 'style' && action.arg) {
      el.style.cssText += ';' + action.arg;
    } else if (action.type === 'remove-attr' && action.arg) {
      el.removeAttribute(action.arg);
    } else if (action.type === 'remove-class' && action.arg) {
      el.classList.remove(action.arg);
    }
  }

  function runAll() {
    for (const rule of rules) {
      let nodes = [document];
      for (const op of rule.selector) {
        nodes = applyOp(nodes, op);
        if (nodes.length === 0) break;
      }
      for (const el of nodes) {
        if (el !== document) applyAction(el, rule.action || null);
      }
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

  if (document.readyState === 'loading') {
    document.addEventListener('DOMContentLoaded', scheduleRun, { once: true });
  } else {
    scheduleRun();
  }
  const mo = new MutationObserver(scheduleRun);
  const root = document.documentElement || document;
  mo.observe(root, { childList: true, subtree: true });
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
            &CleanAdblockFrameObserver::BindReceiver, base::Unretained(this)));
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
    // Verify the cached resources belong to this origin/host before injecting.
    if (!pending_url_.is_valid() || pending_url_.host() != doc_url.host()) {
      return;
    }

    applied_for_current_doc_ = true;

    // 1. Insert validated cosmetic stylesheet directly into Blink (one rule per
    //    line, zero FOUC, zero DOM <style> element).
    if (!pending_hide_css_.empty()) {
      web_frame->GetDocument().InsertStyleSheet(
          blink::WebString::FromUtf8(pending_hide_css_));
    }

    // 2. Execute adblock-rust scriptlets (wrapped with `scriptletGlobals`) in
    //    the page's MAIN world before any page <script> runs.
    if (!pending_injected_script_.empty()) {
      web_frame->ExecuteScript(blink::WebScriptSource(
          blink::WebString::FromUtf8(pending_injected_script_)));
    }

    // 3. Install isolated-world MutationObserver for procedural cosmetic rules
    //    (`:has-text`, `:upward`, `:remove`, etc.) on dynamic SPA feeds.
    if (!pending_procedural_json_.empty()) {
      std::string runner = BuildProceduralRunnerScript(pending_procedural_json_);
      web_frame->ExecuteScriptInIsolatedWorld(
          kCleanProceduralIsolatedWorldId,
          blink::WebScriptSource(blink::WebString::FromUtf8(runner)),
          blink::BackForwardCacheAware::kAllow);
    }
  }

  // content::RenderFrameObserver:
  void DidCommitProvisionalLoad(ui::PageTransition transition) override {
    applied_for_current_doc_ = false;
  }

  void OnDestruct() override { delete this; }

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
};

}  // namespace

CleanContentRendererClient::CleanContentRendererClient() = default;
CleanContentRendererClient::~CleanContentRendererClient() = default;

void CleanContentRendererClient::RenderFrameCreated(
    content::RenderFrame* render_frame) {
  new CleanAdblockFrameObserver(render_frame);
}

void CleanContentRendererClient::RunScriptsAtDocumentStart(
    content::RenderFrame* render_frame) {
  if (auto* observer = CleanAdblockFrameObserver::Get(render_frame)) {
    observer->ApplyAtDocumentStart();
  }
}

}  // namespace clean_engine
