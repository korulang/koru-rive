// oracle/idprobe — dump ref's true component-id map for a .riv file.
//
// Prints, per object in each artboard's m_Objects order:
//   idx  coreType  parentId(raw Id)  resolved-parent coreType
// That answers what parentId=N names in ref's import-time id space —
// the ground truth our decodeImpl slot map must match.
//
// usage: idprobe <file.riv>

#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <string>
#include <vector>

#include "rive/artboard.hpp"
#include "rive/component.hpp"
#include "rive/core.hpp"
#include "rive/file.hpp"
#include "record.hpp"

using namespace rive;

static std::vector<uint8_t> readFile(const char* path)
{
  FILE* fp = fopen(path, "rb");
  if (!fp) { fprintf(stderr, "cannot open %s\n", path); exit(2); }
  fseek(fp, 0, SEEK_END);
  long n = ftell(fp);
  fseek(fp, 0, SEEK_SET);
  std::vector<uint8_t> bytes((size_t)n);
  if (fread(bytes.data(), 1, (size_t)n, fp) != (size_t)n) { fprintf(stderr, "short read\n"); exit(2); }
  fclose(fp);
  return bytes;
}

int main(int argc, char** argv)
{
  if (argc < 2) { fprintf(stderr, "usage: idprobe <file.riv>\n"); return 2; }
  oracle::RecordingFactory factory;
  auto bytes = readFile(argv[1]);
  ImportResult result;
  auto file = File::import(bytes, &factory, &result, nullptr);
  if (result != ImportResult::success || !file) { fprintf(stderr, "import failed result=%d\n", (int)result); return 1; }

  for (size_t ai = 0; ai < file->artboardCount(); ai++)
  {
    Artboard* ab = file->artboard(ai);
    if (ab == nullptr) continue;
    printf("ARTBOARD %s\n", ab->name().c_str());
    // m_Objects is public on Artboard in this rive-cpp rev.
    for (size_t i = 0; i < ab->objects().size(); i++)
    {
      Core* core = ab->objects()[i];
      Component* c = core->as<Component>();
      if (c == nullptr) { printf("%4zu  core=%u  (non-component)\n", i, core->coreType()); continue; }
      auto pid = c->parentId();
      ContainerComponent* par = c->parent();
      printf("%4zu  tk=%u  parentId=%u  parentTk=%s\n", i, c->coreType(),
             (unsigned)pid, par ? std::to_string(par->coreType()).c_str() : "null");
    }
  }
  return 0;
}
