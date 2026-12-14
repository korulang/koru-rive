#include "rive/file.hpp"
#include "rive/nested_artboard.hpp"
#include "rive/artboard.hpp"
#include "rive/generated/core_registry.hpp"
#include "rive/importers/import_stack.hpp"
#include "utils/no_op_factory.hpp"
#include <fstream>
#include <memory>
#include <iostream>
#include <iomanip>
using namespace rive;
int main(int argc,char** argv) {
    if (argc == 1) {
        ImportStack stack;
        for (int key=1;key<=65535;++key) {
            std::unique_ptr<Core> obj(CoreRegistry::makeCoreInstance(key));
            if (!obj) continue;
            bool before=obj->claimsArtboardSlot(stack);
            if (obj->is<Component>()) obj->as<Component>()->parentId(1);
            std::cout<<key<<" "<<before<<" "<<obj->claimsArtboardSlot(stack)<<"\n";
        }
        return 0;
    }
    std::ifstream stream(argv[1],std::ios::binary);
    if (!stream) return 2;
    std::vector<uint8_t> bytes((std::istreambuf_iterator<char>(stream)),{});
    NoOpFactory factory;
    ImportResult status;
    auto file=File::import(bytes,&factory,&status);
    if (!file || status!=ImportResult::success) return 1;
    for (size_t i=0;i<file->artboardCount();++i) {
        auto* artboard=file->artboard(i);
        if (!artboard) return 2;
        for (auto* obj:artboard->objects()) {
            if (!obj) { std::cout<<"0 0 -1 - "; continue; }
            long parent = -1; std::string name;
            if (obj->is<Component>()) {
                auto* c = obj->as<Component>();
                parent = (long)c->parentId();
                name = c->name();
            }
            long target = -1;
            if (obj->is<NestedArtboard>())
                target = (long)obj->as<NestedArtboard>()->artboardId();
            std::cout<<obj->coreType()<<" "<<parent<<" "<<target<<" ";
            if (name.empty()) std::cout<<"-";
            else for (unsigned char ch : name)
                std::cout<<std::hex<<std::setw(2)<<std::setfill('0')<<(int)ch;
            std::cout<<std::dec<<" ";
        }
        std::cout<<"\n";
    }
}
