#ifndef CLEAN_ENGINE_COMMON_CLEAN_CONTENT_CLIENT_H_
#define CLEAN_ENGINE_COMMON_CLEAN_CONTENT_CLIENT_H_

#include <string>
#include <string_view>

#include "content/public/common/content_client.h"

namespace clean_engine {

class CleanContentClient : public content::ContentClient {
 public:
  CleanContentClient();
  ~CleanContentClient() override;

  std::u16string GetLocalizedString(int message_id) override;
  std::string_view GetDataResource(
      int resource_id,
      ui::ResourceScaleFactor scale_factor) override;
  scoped_refptr<base::RefCountedMemory> GetDataResourceBytes(
      int resource_id) override;
  std::string GetDataResourceString(int resource_id) override;
  gfx::Image& GetNativeImageNamed(int resource_id) override;
};

}  // namespace clean_engine

#endif  // CLEAN_ENGINE_COMMON_CLEAN_CONTENT_CLIENT_H_
