"""Build a temporary Rive Metal translation unit for Macs without offline metal."""
import re
import sys
from pathlib import Path

out = Path(sys.argv[1])
def expand(path):
    return re.sub(r'^\s*#\s*include\s*"([^"]+)"',
                  lambda m: '\n' + expand(out/'generated/shaders'/m[1]) + '\n',
                  path.read_text(), flags=re.M)

source = Path('src/metal/render_context_metal_impl.mm').read_text()
source = source.replace('#include "generated/shaders/rive_pls_macosx.metallib.c"', '')
start = source.index('// Load the precompiled shaders.')
end = source.index('m_colorRampPipeline =', start)
code = """
  auto compile = [&](const char* source) {
    NSError* error = nil;
    auto options = [MTLCompileOptions new];
    options.languageVersion = MTLLanguageVersion2_3;
    options.preserveInvariance = YES;
    auto lib = [m_gpu newLibraryWithSource:[NSString stringWithUTF8String:source]
                                  options:options error:&error];
    if (!lib) { NSLog(@"%@", error); abort(); }
    return lib;
  };
"""
for name in ['draw','color_ramp','tessellate']:
    shader = expand(Path('src/shaders/metal')/(name+'.metal'))
    code += f'  auto {name}Lib = compile(R"MSL({shader})MSL");\n'
code += '  m_plsPrecompiledLibrary = drawLib;\n  '
tail = source[end:]
for name in ['color_ramp','tessellate']:
    tail = tail.replace('m_gpu, m_plsPrecompiledLibrary);', f'm_gpu, {name}Lib);', 1)
(out/'render_context_metal_impl.mm').write_text(source[:start] + code + tail)
