// vmdump — dump bound ViewModelInstance property values for SM-condition audit.
// usage: vmdump <file.riv> [artboardName] [propIds csv]
// Prints per bound instance: instance index, viewModel id, then each requested
// propId -> dataType + numeric/bool/string value.
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <string>
#include <vector>
#include "record.hpp"
#include "rive/file.hpp"
#include "rive/artboard.hpp"
#include "rive/animation/state_machine_instance.hpp"
#include "rive/animation/linear_animation_instance.hpp"
#include "rive/animation/nested_state_machine.hpp"
#include "rive/animation/state_machine_layer.hpp"
#include "rive/data_bind/data_context.hpp"
#include "rive/viewmodel/viewmodel_instance.hpp"
#include "rive/viewmodel/viewmodel_instance_number.hpp"
#include "rive/viewmodel/viewmodel_instance_boolean.hpp"
#include "rive/viewmodel/viewmodel_instance_string.hpp"
#include "rive/viewmodel/viewmodel_instance_enum.hpp"
#include "rive/viewmodel/viewmodel_instance_trigger.hpp"
#include "rive/viewmodel/viewmodel_instance_color.hpp"
#include "rive/viewmodel/viewmodel_instance_list.hpp"
#include "rive/viewmodel/viewmodel_instance_artboard.hpp"

using namespace rive;

static std::vector<uint8_t> readFile(const char* path)
{
  FILE* f = fopen(path, "rb");
  if (!f) return {};
  fseek(f, 0, SEEK_END); long n = ftell(f); fseek(f, 0, SEEK_SET);
  std::vector<uint8_t> b(n);
  if (fread(b.data(), 1, n, f) != (size_t)n) { fclose(f); return {}; }
  fclose(f); return b;
}

static const char* dtName(DataType t)
{
  switch (t) {
    case DataType::number: return "number";
    case DataType::boolean: return "boolean";
    case DataType::string: return "string";
    case DataType::enumType: return "enum";
    case DataType::trigger: return "trigger";
    case DataType::color: return "color";
    case DataType::list: return "list";
    case DataType::viewModel: return "viewModel";
    case DataType::assetImage: return "assetImage";
    case DataType::assetFont: return "assetFont";
    case DataType::assetBlob: return "assetBlob";
    default: return "?";
  }
}

int main(int argc, char** argv)
{
  if (argc < 2) { fprintf(stderr, "usage: vmdump <file.riv> [artboardName] [propIds csv]\n"); return 2; }
  const char* wantAb = argc > 2 ? argv[2] : "Main_Artboard";
  std::vector<uint32_t> props;
  if (argc > 3) {
    char* s = strdup(argv[3]); char* tok = strtok(s, ",");
    while (tok) { props.push_back((uint32_t)atoi(tok)); tok = strtok(nullptr, ","); }
    free(s);
  }

  auto bytes = readFile(argv[1]);
  ImportResult result;
  NoOpFactory factory;
  auto file = File::import(bytes, &factory, &result, nullptr);
  if (result != ImportResult::success || !file) { fprintf(stderr, "import failed\n"); return 1; }

  for (size_t ai = 0; ai < file->artboardCount(); ai++)
  {
    auto ab = file->artboard(ai);
    if (!ab || ab->name() != wantAb) continue;
    printf("ARTBOARD %s\n", ab->name().c_str());
    auto inst = ab->instance();
    std::unique_ptr<StateMachineInstance> sm;
    if (inst->stateMachineCount() > 0) sm = inst->stateMachineAt(0);
    if (sm) { for (int i = 0; i < 3; i++) sm->advanceAndApply(1.0f/30.0f); }

    if (sm) sm->completeViewModelInstances();
    auto dc = sm ? sm->dataContext() : nullptr;
    if (!dc) { printf("NODATACONTEXT\n"); return 1; }

    // Walk every ViewModelInstance the context holds; dump requested props.
    size_t n = dc->viewModelInstances().size();
    printf("VMINSTANCES %zu\n", n);
    for (size_t ii = 0; ii < n; ii++)
    {
      auto vmi = dc->viewModelInstances()[ii];
      if (!vmi) continue;
      printf("VMINST %zu vmId=%u name=%s\n", ii, vmi->viewModelId(), vmi->name().c_str());
      if (props.empty()) continue;
      for (uint32_t pid : props)
      {
        auto pv = vmi->propertyValue(pid);
        if (!pv) { printf("  prop %u = <none>\n", pid); continue; }
        if (pv->is<ViewModelInstanceNumber>()) { auto num = static_cast<ViewModelInstanceNumber*>(pv); printf("  prop %u number val=%g\n", pid, (double)num->propertyValue()); }
        else if (pv->is<ViewModelInstanceBoolean>()) { auto bl = static_cast<ViewModelInstanceBoolean*>(pv); printf("  prop %u boolean val=%d\n", pid, (int)bl->propertyValue()); }
        else if (pv->is<ViewModelInstanceString>()) { auto st = static_cast<ViewModelInstanceString*>(pv); printf("  prop %u string val=%s\n", pid, st->propertyValue().c_str()); }
        else if (pv->is<ViewModelInstanceEnum>()) { auto en = static_cast<ViewModelInstanceEnum*>(pv); printf("  prop %u enum val=%u\n", pid, (unsigned)en->propertyValue()); }
        else if (pv->is<ViewModelInstanceTrigger>()) { printf("  prop %u trigger\n", pid); }
        else printf("  prop %u <other>\n", pid);
      }
    }
    return 0;
  }
  fprintf(stderr, "artboard %s not found\n", wantAb);
  return 1;
}
