//! Headless one-shot diagnostic for a captured script_gpu.Draw. No window,
//! presentation, or scene compositor. Build with the Vulkan SDK and Zig.
const std = @import("std");
const gpu = @import("gpu");
const vk = @cImport({
    @cInclude("vulkan/vulkan.h");
});

fn check(result: vk.VkResult) !void {
    if (result != vk.VK_SUCCESS) {
        std.debug.print("Vulkan error {d}\n", .{result});
        return error.Vulkan;
    }
}

fn info(comptime T: type, tag: vk.VkStructureType) T {
    var value = std.mem.zeroes(T);
    value.sType = tag;
    return value;
}

const Device = struct {
    dev: vk.VkDevice,
    memory: vk.VkPhysicalDeviceMemoryProperties,

    fn alloc(d: Device, req: vk.VkMemoryRequirements, flags: u32) !vk.VkDeviceMemory {
        for (0..d.memory.memoryTypeCount) |i| {
            if (req.memoryTypeBits & (@as(u32, 1) << @intCast(i)) == 0 or
                d.memory.memoryTypes[i].propertyFlags & flags != flags) continue;
            var ai = info(vk.VkMemoryAllocateInfo, vk.VK_STRUCTURE_TYPE_MEMORY_ALLOCATE_INFO);
            ai.memoryTypeIndex = @intCast(i);
            ai.allocationSize = req.size;
            var mem: vk.VkDeviceMemory = null;
            try check(vk.vkAllocateMemory(d.dev, &ai, null, &mem));
            return mem;
        }
        return error.NoMemoryType;
    }
};

const Buffer = struct {
    dev: vk.VkDevice,
    handle: vk.VkBuffer,
    memory: vk.VkDeviceMemory,
    data: []u8,

    fn init(d: Device, size: usize, usage: u32) !Buffer {
        var bi = info(vk.VkBufferCreateInfo, vk.VK_STRUCTURE_TYPE_BUFFER_CREATE_INFO);
        bi.size = size;
        bi.usage = usage;
        var buf: vk.VkBuffer = null;
        try check(vk.vkCreateBuffer(d.dev, &bi, null, &buf));
        errdefer vk.vkDestroyBuffer(d.dev, buf, null);
        var req: vk.VkMemoryRequirements = undefined;
        vk.vkGetBufferMemoryRequirements(d.dev, buf, &req);
        const mem = try d.alloc(req, vk.VK_MEMORY_PROPERTY_HOST_VISIBLE_BIT | vk.VK_MEMORY_PROPERTY_HOST_COHERENT_BIT);
        errdefer vk.vkFreeMemory(d.dev, mem, null);
        try check(vk.vkBindBufferMemory(d.dev, buf, mem, 0));
        var data: ?*anyopaque = null;
        try check(vk.vkMapMemory(d.dev, mem, 0, size, 0, &data));
        return .{ .dev = d.dev, .handle = buf, .memory = mem, .data = @as([*]u8, @ptrCast(data.?))[0..size] };
    }
    fn deinit(b: Buffer) void {
        vk.vkUnmapMemory(b.dev, b.memory);
        vk.vkDestroyBuffer(b.dev, b.handle, null);
        vk.vkFreeMemory(b.dev, b.memory, null);
    }
};

fn draw(packet: gpu.Draw, output: []const u8) !void {
    try packet.validate();
    var ci = info(vk.VkInstanceCreateInfo, vk.VK_STRUCTURE_TYPE_INSTANCE_CREATE_INFO);
    const mac = @import("builtin").os.tag == .macos;
    const portability = [_][*c]const u8{"VK_KHR_portability_enumeration"};
    if (mac) {
        ci.flags = vk.VK_INSTANCE_CREATE_ENUMERATE_PORTABILITY_BIT_KHR;
        ci.enabledExtensionCount = 1;
        ci.ppEnabledExtensionNames = &portability;
    }
    var instance: vk.VkInstance = null;
    try check(vk.vkCreateInstance(&ci, null, &instance));
    defer vk.vkDestroyInstance(instance, null);
    var n: u32 = 0;
    var devices: [16]vk.VkPhysicalDevice = undefined;
    n = devices.len;
    try check(vk.vkEnumeratePhysicalDevices(instance, &n, &devices));
    if (n == 0) return error.NoDevice;
    const phys = devices[0];
    var props: vk.VkPhysicalDeviceProperties = undefined;
    vk.vkGetPhysicalDeviceProperties(phys, &props);
    std.debug.print("Vulkan draw on {s}\n", .{std.mem.sliceTo(&props.deviceName, 0)});
    var families: [64]vk.VkQueueFamilyProperties = undefined;
    n = families.len;
    vk.vkGetPhysicalDeviceQueueFamilyProperties(phys, &n, &families);
    const family: u32 = for (families[0..n], 0..) |f, i| {
        if (f.queueFlags & vk.VK_QUEUE_GRAPHICS_BIT != 0) break @intCast(i);
    } else return error.NoGraphicsQueue;
    var qci = info(vk.VkDeviceQueueCreateInfo, vk.VK_STRUCTURE_TYPE_DEVICE_QUEUE_CREATE_INFO);
    qci.queueFamilyIndex = family;
    qci.queueCount = 1;
    qci.pQueuePriorities = &@as(f32, 1);
    var di = info(vk.VkDeviceCreateInfo, vk.VK_STRUCTURE_TYPE_DEVICE_CREATE_INFO);
    di.queueCreateInfoCount = 1;
    di.pQueueCreateInfos = &qci;
    const subset = [_][*c]const u8{"VK_KHR_portability_subset"};
    var extensions: [1024]vk.VkExtensionProperties = undefined;
    n = extensions.len;
    try check(vk.vkEnumerateDeviceExtensionProperties(phys, null, &n, &extensions));
    for (extensions[0..n]) |ext| {
        if (std.mem.eql(u8, std.mem.sliceTo(&ext.extensionName, 0), "VK_KHR_portability_subset")) {
            di.enabledExtensionCount = 1;
            di.ppEnabledExtensionNames = &subset;
        }
    }
    var dev: vk.VkDevice = null;
    try check(vk.vkCreateDevice(phys, &di, null, &dev));
    defer vk.vkDestroyDevice(dev, null);
    var queue: vk.VkQueue = null;
    vk.vkGetDeviceQueue(dev, family, 0, &queue);
    var d = Device{ .dev = dev, .memory = undefined };
    vk.vkGetPhysicalDeviceMemoryProperties(phys, &d.memory);

    const uniform = try Buffer.init(d, packet.uniform.len, vk.VK_BUFFER_USAGE_UNIFORM_BUFFER_BIT);
    defer uniform.deinit();
    @memcpy(uniform.data, packet.uniform);
    const instanced = packet.pipeline.layout == .instance_float4;
    const stream = if (instanced) try Buffer.init(d, packet.instances.len, vk.VK_BUFFER_USAGE_VERTEX_BUFFER_BIT) else null;
    defer if (stream) |v| v.deinit();
    if (stream) |v| @memcpy(v.data, packet.instances);
    const w = packet.width;
    const h = packet.height;
    const pixels = try Buffer.init(d, w * h * 4, vk.VK_BUFFER_USAGE_TRANSFER_DST_BIT);
    defer pixels.deinit();
    const format = vk.VK_FORMAT_R8G8B8A8_UNORM;
    var ii = info(vk.VkImageCreateInfo, vk.VK_STRUCTURE_TYPE_IMAGE_CREATE_INFO);
    ii.imageType = vk.VK_IMAGE_TYPE_2D;
    ii.format = format;
    ii.extent = .{ .width = w, .height = h, .depth = 1 };
    ii.mipLevels = 1;
    ii.arrayLayers = 1;
    ii.samples = vk.VK_SAMPLE_COUNT_1_BIT;
    ii.usage = vk.VK_IMAGE_USAGE_COLOR_ATTACHMENT_BIT | vk.VK_IMAGE_USAGE_TRANSFER_SRC_BIT;
    var image: vk.VkImage = null;
    var memory: vk.VkDeviceMemory = null;
    defer if (memory != null) vk.vkFreeMemory(dev, memory, null);
    try check(vk.vkCreateImage(dev, &ii, null, &image));
    defer vk.vkDestroyImage(dev, image, null);
    var req: vk.VkMemoryRequirements = undefined;
    vk.vkGetImageMemoryRequirements(dev, image, &req);
    memory = try d.alloc(req, 0);
    try check(vk.vkBindImageMemory(dev, image, memory, 0));
    var vi = info(vk.VkImageViewCreateInfo, vk.VK_STRUCTURE_TYPE_IMAGE_VIEW_CREATE_INFO);
    vi.image = image;
    vi.viewType = vk.VK_IMAGE_VIEW_TYPE_2D;
    vi.format = format;
    vi.subresourceRange.aspectMask = vk.VK_IMAGE_ASPECT_COLOR_BIT;
    vi.subresourceRange.levelCount = 1;
    vi.subresourceRange.layerCount = 1;
    var view: vk.VkImageView = null;
    try check(vk.vkCreateImageView(dev, &vi, null, &view));
    defer vk.vkDestroyImageView(dev, view, null);

    var attachment = std.mem.zeroes(vk.VkAttachmentDescription);
    attachment.format = format;
    attachment.samples = vk.VK_SAMPLE_COUNT_1_BIT;
    attachment.loadOp = vk.VK_ATTACHMENT_LOAD_OP_CLEAR;
    attachment.storeOp = vk.VK_ATTACHMENT_STORE_OP_STORE;
    attachment.stencilLoadOp = vk.VK_ATTACHMENT_LOAD_OP_DONT_CARE;
    attachment.stencilStoreOp = vk.VK_ATTACHMENT_STORE_OP_DONT_CARE;
    attachment.finalLayout = vk.VK_IMAGE_LAYOUT_TRANSFER_SRC_OPTIMAL;
    const color = vk.VkAttachmentReference{ .attachment = 0, .layout = vk.VK_IMAGE_LAYOUT_COLOR_ATTACHMENT_OPTIMAL };
    var sub = std.mem.zeroes(vk.VkSubpassDescription);
    sub.colorAttachmentCount = 1;
    sub.pColorAttachments = &color;
    var dep = std.mem.zeroes(vk.VkSubpassDependency);
    dep.dstSubpass = vk.VK_SUBPASS_EXTERNAL;
    dep.srcStageMask = vk.VK_PIPELINE_STAGE_COLOR_ATTACHMENT_OUTPUT_BIT;
    dep.dstStageMask = vk.VK_PIPELINE_STAGE_TRANSFER_BIT;
    dep.srcAccessMask = vk.VK_ACCESS_COLOR_ATTACHMENT_WRITE_BIT;
    dep.dstAccessMask = vk.VK_ACCESS_TRANSFER_READ_BIT;
    var ri = info(vk.VkRenderPassCreateInfo, vk.VK_STRUCTURE_TYPE_RENDER_PASS_CREATE_INFO);
    ri.attachmentCount = 1;
    ri.pAttachments = &attachment;
    ri.subpassCount = 1;
    ri.pSubpasses = &sub;
    ri.dependencyCount = 1;
    ri.pDependencies = &dep;
    var pass: vk.VkRenderPass = null;
    try check(vk.vkCreateRenderPass(dev, &ri, null, &pass));
    defer vk.vkDestroyRenderPass(dev, pass, null);
    var fi = info(vk.VkFramebufferCreateInfo, vk.VK_STRUCTURE_TYPE_FRAMEBUFFER_CREATE_INFO);
    fi.renderPass = pass;
    fi.attachmentCount = 1;
    fi.pAttachments = &view;
    fi.width = w;
    fi.height = h;
    fi.layers = 1;
    var fb: vk.VkFramebuffer = null;
    try check(vk.vkCreateFramebuffer(dev, &fi, null, &fb));
    defer vk.vkDestroyFramebuffer(dev, fb, null);

    const binding = vk.VkDescriptorSetLayoutBinding{ .binding = 0, .descriptorCount = 1, .descriptorType = vk.VK_DESCRIPTOR_TYPE_UNIFORM_BUFFER, .stageFlags = vk.VK_SHADER_STAGE_VERTEX_BIT | vk.VK_SHADER_STAGE_FRAGMENT_BIT, .pImmutableSamplers = null };
    var li = info(vk.VkDescriptorSetLayoutCreateInfo, vk.VK_STRUCTURE_TYPE_DESCRIPTOR_SET_LAYOUT_CREATE_INFO);
    li.bindingCount = 1;
    li.pBindings = &binding;
    var setLayout: vk.VkDescriptorSetLayout = null;
    try check(vk.vkCreateDescriptorSetLayout(dev, &li, null, &setLayout));
    defer vk.vkDestroyDescriptorSetLayout(dev, setLayout, null);
    var pl = info(vk.VkPipelineLayoutCreateInfo, vk.VK_STRUCTURE_TYPE_PIPELINE_LAYOUT_CREATE_INFO);
    pl.setLayoutCount = 1;
    pl.pSetLayouts = &setLayout;
    var layout: vk.VkPipelineLayout = null;
    try check(vk.vkCreatePipelineLayout(dev, &pl, null, &layout));
    defer vk.vkDestroyPipelineLayout(dev, layout, null);
    const poolSize = vk.VkDescriptorPoolSize{ .type = vk.VK_DESCRIPTOR_TYPE_UNIFORM_BUFFER, .descriptorCount = 1 };
    var pi = info(vk.VkDescriptorPoolCreateInfo, vk.VK_STRUCTURE_TYPE_DESCRIPTOR_POOL_CREATE_INFO);
    pi.maxSets = 1;
    pi.poolSizeCount = 1;
    pi.pPoolSizes = &poolSize;
    var pool: vk.VkDescriptorPool = null;
    try check(vk.vkCreateDescriptorPool(dev, &pi, null, &pool));
    defer vk.vkDestroyDescriptorPool(dev, pool, null);
    var ai = info(vk.VkDescriptorSetAllocateInfo, vk.VK_STRUCTURE_TYPE_DESCRIPTOR_SET_ALLOCATE_INFO);
    ai.descriptorPool = pool;
    ai.descriptorSetCount = 1;
    ai.pSetLayouts = &setLayout;
    var set: vk.VkDescriptorSet = null;
    try check(vk.vkAllocateDescriptorSets(dev, &ai, &set));
    const ubo = vk.VkDescriptorBufferInfo{ .buffer = uniform.handle, .offset = 0, .range = uniform.data.len };
    var write = info(vk.VkWriteDescriptorSet, vk.VK_STRUCTURE_TYPE_WRITE_DESCRIPTOR_SET);
    write.dstSet = set;
    write.descriptorType = vk.VK_DESCRIPTOR_TYPE_UNIFORM_BUFFER;
    write.descriptorCount = 1;
    write.pBufferInfo = &ubo;
    vk.vkUpdateDescriptorSets(dev, 1, &write, 0, null);

    const spv = packet.pipeline.shader.spirv;
    if (spv.len % 4 != 0 or spv.len < 20) return error.Invalid;
    var si = info(vk.VkShaderModuleCreateInfo, vk.VK_STRUCTURE_TYPE_SHADER_MODULE_CREATE_INFO);
    si.codeSize = spv.len;
    si.pCode = @ptrCast(@alignCast(spv.ptr));
    var shader: vk.VkShaderModule = null;
    try check(vk.vkCreateShaderModule(dev, &si, null, &shader));
    defer vk.vkDestroyShaderModule(dev, shader, null);
    var stages = [_]vk.VkPipelineShaderStageCreateInfo{info(vk.VkPipelineShaderStageCreateInfo, vk.VK_STRUCTURE_TYPE_PIPELINE_SHADER_STAGE_CREATE_INFO)} ** 2;
    stages[0].module = shader;
    stages[0].stage = vk.VK_SHADER_STAGE_VERTEX_BIT;
    stages[0].pName = "vs_main";
    stages[1].module = shader;
    stages[1].stage = vk.VK_SHADER_STAGE_FRAGMENT_BIT;
    stages[1].pName = "fs_main";
    const attr = vk.VkVertexInputAttributeDescription{ .location = 0, .binding = 0, .format = vk.VK_FORMAT_R32G32B32A32_SFLOAT, .offset = 0 };
    const vb = vk.VkVertexInputBindingDescription{ .binding = 0, .stride = 16, .inputRate = vk.VK_VERTEX_INPUT_RATE_INSTANCE };
    var vertex = info(vk.VkPipelineVertexInputStateCreateInfo, vk.VK_STRUCTURE_TYPE_PIPELINE_VERTEX_INPUT_STATE_CREATE_INFO);
    if (instanced) {
        vertex.vertexBindingDescriptionCount = 1;
        vertex.pVertexBindingDescriptions = &vb;
        vertex.vertexAttributeDescriptionCount = 1;
        vertex.pVertexAttributeDescriptions = &attr;
    }
    var assembly = info(vk.VkPipelineInputAssemblyStateCreateInfo, vk.VK_STRUCTURE_TYPE_PIPELINE_INPUT_ASSEMBLY_STATE_CREATE_INFO);
    assembly.topology = vk.VK_PRIMITIVE_TOPOLOGY_TRIANGLE_LIST;
    const viewport = vk.VkViewport{ .x = 0, .y = 0, .width = @floatFromInt(w), .height = @floatFromInt(h), .minDepth = 0, .maxDepth = 1 };
    const area = vk.VkRect2D{ .offset = .{ .x = 0, .y = 0 }, .extent = .{ .width = w, .height = h } };
    var vp = info(vk.VkPipelineViewportStateCreateInfo, vk.VK_STRUCTURE_TYPE_PIPELINE_VIEWPORT_STATE_CREATE_INFO);
    vp.viewportCount = 1;
    vp.pViewports = &viewport;
    vp.scissorCount = 1;
    vp.pScissors = &area;
    var raster = info(vk.VkPipelineRasterizationStateCreateInfo, vk.VK_STRUCTURE_TYPE_PIPELINE_RASTERIZATION_STATE_CREATE_INFO);
    raster.lineWidth = 1;
    var samples = info(vk.VkPipelineMultisampleStateCreateInfo, vk.VK_STRUCTURE_TYPE_PIPELINE_MULTISAMPLE_STATE_CREATE_INFO);
    samples.rasterizationSamples = vk.VK_SAMPLE_COUNT_1_BIT;
    var target = std.mem.zeroes(vk.VkPipelineColorBlendAttachmentState);
    target.colorWriteMask = 15;
    target.blendEnable = @intFromBool(packet.pipeline.blend == .additive);
    target.srcColorBlendFactor = vk.VK_BLEND_FACTOR_ONE;
    target.dstColorBlendFactor = vk.VK_BLEND_FACTOR_ONE;
    target.srcAlphaBlendFactor = vk.VK_BLEND_FACTOR_ONE;
    target.dstAlphaBlendFactor = vk.VK_BLEND_FACTOR_ONE;
    var blending = info(vk.VkPipelineColorBlendStateCreateInfo, vk.VK_STRUCTURE_TYPE_PIPELINE_COLOR_BLEND_STATE_CREATE_INFO);
    blending.attachmentCount = 1;
    blending.pAttachments = &target;
    var graphics = info(vk.VkGraphicsPipelineCreateInfo, vk.VK_STRUCTURE_TYPE_GRAPHICS_PIPELINE_CREATE_INFO);
    graphics.stageCount = 2;
    graphics.pStages = &stages;
    graphics.pVertexInputState = &vertex;
    graphics.pInputAssemblyState = &assembly;
    graphics.pViewportState = &vp;
    graphics.pRasterizationState = &raster;
    graphics.pMultisampleState = &samples;
    graphics.pColorBlendState = &blending;
    graphics.layout = layout;
    graphics.renderPass = pass;
    var pipeline: vk.VkPipeline = null;
    try check(vk.vkCreateGraphicsPipelines(dev, null, 1, &graphics, null, &pipeline));
    defer vk.vkDestroyPipeline(dev, pipeline, null);

    var cp = info(vk.VkCommandPoolCreateInfo, vk.VK_STRUCTURE_TYPE_COMMAND_POOL_CREATE_INFO);
    cp.queueFamilyIndex = family;
    var commandPool: vk.VkCommandPool = null;
    try check(vk.vkCreateCommandPool(dev, &cp, null, &commandPool));
    defer vk.vkDestroyCommandPool(dev, commandPool, null);
    var ca = info(vk.VkCommandBufferAllocateInfo, vk.VK_STRUCTURE_TYPE_COMMAND_BUFFER_ALLOCATE_INFO);
    ca.commandPool = commandPool;
    ca.commandBufferCount = 1;
    var cmd: vk.VkCommandBuffer = null;
    try check(vk.vkAllocateCommandBuffers(dev, &ca, &cmd));
    const begin = info(vk.VkCommandBufferBeginInfo, vk.VK_STRUCTURE_TYPE_COMMAND_BUFFER_BEGIN_INFO);
    try check(vk.vkBeginCommandBuffer(cmd, &begin));
    const clear = std.mem.zeroes(vk.VkClearValue);
    var rp = info(vk.VkRenderPassBeginInfo, vk.VK_STRUCTURE_TYPE_RENDER_PASS_BEGIN_INFO);
    rp.renderPass = pass;
    rp.framebuffer = fb;
    rp.renderArea = area;
    rp.clearValueCount = 1;
    rp.pClearValues = &clear;
    vk.vkCmdBeginRenderPass(cmd, &rp, vk.VK_SUBPASS_CONTENTS_INLINE);
    vk.vkCmdBindPipeline(cmd, vk.VK_PIPELINE_BIND_POINT_GRAPHICS, pipeline);
    vk.vkCmdBindDescriptorSets(cmd, vk.VK_PIPELINE_BIND_POINT_GRAPHICS, layout, 0, 1, &set, 0, null);
    if (stream) |v| vk.vkCmdBindVertexBuffers(cmd, 0, 1, &v.handle, &@as(u64, 0));
    vk.vkCmdDraw(cmd, packet.vertices, packet.count, 0, 0);
    vk.vkCmdEndRenderPass(cmd);
    var copy = std.mem.zeroes(vk.VkBufferImageCopy);
    copy.imageSubresource.aspectMask = vk.VK_IMAGE_ASPECT_COLOR_BIT;
    copy.imageSubresource.layerCount = 1;
    copy.imageExtent = ii.extent;
    vk.vkCmdCopyImageToBuffer(cmd, image, vk.VK_IMAGE_LAYOUT_TRANSFER_SRC_OPTIMAL, pixels.handle, 1, &copy);
    var barrier = info(vk.VkMemoryBarrier, vk.VK_STRUCTURE_TYPE_MEMORY_BARRIER);
    barrier.srcAccessMask = vk.VK_ACCESS_TRANSFER_WRITE_BIT;
    barrier.dstAccessMask = vk.VK_ACCESS_HOST_READ_BIT;
    vk.vkCmdPipelineBarrier(cmd, vk.VK_PIPELINE_STAGE_TRANSFER_BIT, vk.VK_PIPELINE_STAGE_HOST_BIT, 0, 1, &barrier, 0, null, 0, null);
    try check(vk.vkEndCommandBuffer(cmd));
    var submit = info(vk.VkSubmitInfo, vk.VK_STRUCTURE_TYPE_SUBMIT_INFO);
    submit.commandBufferCount = 1;
    submit.pCommandBuffers = &cmd;
    try check(vk.vkQueueSubmit(queue, 1, &submit, null));
    try check(vk.vkQueueWaitIdle(queue));
    try std.fs.cwd().writeFile(.{ .sub_path = output, .data = pixels.data });
}

pub fn main() !void {
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const args = try std.process.argsAlloc(a);
    if (args.len != 2) return error.ExpectedPassName;
    const name = args[1];
    const cwd = std.fs.cwd();
    const src = try cwd.readFileAlloc(a, try std.mem.concat(a, u8, &.{ name, ".spv" }), 65536);
    const words = try a.alignedAlloc(u8, .@"4", src.len);
    @memcpy(words, src);
    const shader = gpu.Shader{ .name = name, .metallib = "", .spirv = words };
    const uniform = try cwd.readFileAlloc(a, try std.mem.concat(a, u8, &.{ name, ".uniform" }), 4096);
    const instances = try cwd.readFileAlloc(a, try std.mem.concat(a, u8, &.{ name, ".instances" }), 65536);
    const meta = try cwd.readFileAlloc(a, try std.mem.concat(a, u8, &.{ name, ".json" }), 1024);
    const m = try std.json.parseFromSliceLeaky(struct { width: u32, height: u32, vertices: u32, count: u32, additive: bool, instanced: bool }, a, meta, .{});
    try draw(.{
        .pipeline = .{
            .shader = &shader,
            .layout = if (m.instanced) .instance_float4 else .none,
            .blend = if (m.additive) .additive else .replace,
        },
        .width = m.width,
        .height = m.height,
        .uniform = uniform,
        .instances = instances,
        .vertices = m.vertices,
        .count = m.count,
        // This probe reads the isolated render target before the image transform.
        .scale = .{ 1, 1 },
        .opacity = 1,
    }, try std.mem.concat(a, u8, &.{ name, ".vulkan" }));
}
