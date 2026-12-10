#ifndef CLEAN_ENGINE_RENDERER_CLEAN_CONTENT_RENDERER_CLIENT_H_
#define CLEAN_ENGINE_RENDERER_CLEAN_CONTENT_RENDERER_CLIENT_H_

#include "content/public/renderer/content_renderer_client.h"

namespace clean_engine {

class CleanContentRendererClient : public content::ContentRendererClient {
 public:
  CleanContentRendererClient();
  CleanContentRendererClient(const CleanContentRendererClient&) = delete;
  CleanContentRendererClient& operator=(const CleanContentRendererClient&) =
      delete;
  ~CleanContentRendererClient() override;

  // content::ContentRendererClient:
  void RenderFrameCreated(content::RenderFrame* render_frame) override;
  void RunScriptsAtDocumentStart(content::RenderFrame* render_frame) override;
};

}  // namespace clean_engine

#endif  // CLEAN_ENGINE_RENDERER_CLEAN_CONTENT_RENDERER_CLIENT_H_
