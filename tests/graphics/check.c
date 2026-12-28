// Has the graphics card compute something, and checks every word of the answer.
//
// check SHADER MEGABYTES ROUNDS THREADS
//
// Each thread has a Vulkan of its own. In every round it writes random words where the card can see them, has the card
// copy them to its own memory, mix them, and copy the result back, and then does the same on the CPU to compare.
#include <pthread.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <vulkan/vulkan.h>

#define DO(call) do { VkResult r_ = (call); if (r_ != VK_SUCCESS) { \
    fprintf(stderr, "%s:%d: %s gave %d\n", __FILE__, __LINE__, #call, r_); exit(2); } } while (0)

static uint32_t *shader;
static size_t shader_size;
static uint32_t count;
static int rounds;

typedef struct { VkBuffer buffer; VkDeviceMemory memory; } Place;

static Place place(VkPhysicalDevice card, VkDevice d, VkDeviceSize size, VkBufferUsageFlags use, VkMemoryPropertyFlags want) {
    Place p;
    DO(vkCreateBuffer(d, &(VkBufferCreateInfo){ .sType = VK_STRUCTURE_TYPE_BUFFER_CREATE_INFO, .size = size, .usage = use }, 0, &p.buffer));
    VkMemoryRequirements needs;
    vkGetBufferMemoryRequirements(d, p.buffer, &needs);
    VkPhysicalDeviceMemoryProperties kinds;
    vkGetPhysicalDeviceMemoryProperties(card, &kinds);
    for (uint32_t i = 0; i < kinds.memoryTypeCount; i++) {
        if (!(needs.memoryTypeBits >> i & 1) || (kinds.memoryTypes[i].propertyFlags & want) != want) continue;
        DO(vkAllocateMemory(d, &(VkMemoryAllocateInfo){ .sType = VK_STRUCTURE_TYPE_MEMORY_ALLOCATE_INFO, .allocationSize = needs.size, .memoryTypeIndex = i }, 0, &p.memory));
        DO(vkBindBufferMemory(d, p.buffer, p.memory, 0));
        return p;
    }
    fprintf(stderr, "no memory of the kind %x\n", want);
    exit(2);
}

static uint32_t mix(uint32_t v, uint32_t n, uint32_t salt) {
    v ^= n * 2654435761u + salt;
    for (int i = 0; i < 16; i++) { v ^= v << 13; v ^= v >> 17; v ^= v << 5; }
    return v;
}

static void *work(void *number) {
    VkInstance instance;
    DO(vkCreateInstance(&(VkInstanceCreateInfo){ .sType = VK_STRUCTURE_TYPE_INSTANCE_CREATE_INFO,
        .pApplicationInfo = &(VkApplicationInfo){ .sType = VK_STRUCTURE_TYPE_APPLICATION_INFO, .apiVersion = VK_API_VERSION_1_1 } }, 0, &instance));
    VkPhysicalDevice cards[8], card = 0;
    uint32_t n = 8;
    if (vkEnumeratePhysicalDevices(instance, &n, cards) < 0) n = 0;
    VkPhysicalDeviceProperties facts;
    for (uint32_t i = 0; i < n && !card; i++) {
        vkGetPhysicalDeviceProperties(cards[i], &facts);
        if (facts.deviceType != VK_PHYSICAL_DEVICE_TYPE_CPU) card = cards[i];
    }
    if (!card) { fprintf(stderr, "no graphics card\n"); exit(3); }
    if (!number) printf("%s\n", facts.deviceName);

    float first = 1;
    VkDevice d;
    DO(vkCreateDevice(card, &(VkDeviceCreateInfo){ .sType = VK_STRUCTURE_TYPE_DEVICE_CREATE_INFO, .queueCreateInfoCount = 1,
        .pQueueCreateInfos = &(VkDeviceQueueCreateInfo){ .sType = VK_STRUCTURE_TYPE_DEVICE_QUEUE_CREATE_INFO, .queueCount = 1, .pQueuePriorities = &first } }, 0, &d));
    VkQueue queue;
    vkGetDeviceQueue(d, 0, 0, &queue);

    VkDeviceSize size = (VkDeviceSize)count * 4;
    VkMemoryPropertyFlags shared = VK_MEMORY_PROPERTY_HOST_VISIBLE_BIT | VK_MEMORY_PROPERTY_HOST_COHERENT_BIT;
    VkBufferUsageFlags both = VK_BUFFER_USAGE_TRANSFER_SRC_BIT | VK_BUFFER_USAGE_TRANSFER_DST_BIT;
    Place in = place(card, d, size, both, shared), out = place(card, d, size, both, shared);
    Place from = place(card, d, size, both | VK_BUFFER_USAGE_STORAGE_BUFFER_BIT, VK_MEMORY_PROPERTY_DEVICE_LOCAL_BIT);
    Place to = place(card, d, size, both | VK_BUFFER_USAGE_STORAGE_BUFFER_BIT, VK_MEMORY_PROPERTY_DEVICE_LOCAL_BIT);
    uint32_t *given, *got;
    DO(vkMapMemory(d, in.memory, 0, size, 0, (void **)&given));
    DO(vkMapMemory(d, out.memory, 0, size, 0, (void **)&got));

    VkDescriptorSetLayoutBinding slots[2];
    for (int i = 0; i < 2; i++) slots[i] = (VkDescriptorSetLayoutBinding){ i, VK_DESCRIPTOR_TYPE_STORAGE_BUFFER, 1, VK_SHADER_STAGE_COMPUTE_BIT, 0 };
    VkDescriptorSetLayout sets;
    DO(vkCreateDescriptorSetLayout(d, &(VkDescriptorSetLayoutCreateInfo){ .sType = VK_STRUCTURE_TYPE_DESCRIPTOR_SET_LAYOUT_CREATE_INFO, .bindingCount = 2, .pBindings = slots }, 0, &sets));
    VkPipelineLayout layout;
    DO(vkCreatePipelineLayout(d, &(VkPipelineLayoutCreateInfo){ .sType = VK_STRUCTURE_TYPE_PIPELINE_LAYOUT_CREATE_INFO, .setLayoutCount = 1, .pSetLayouts = &sets,
        .pushConstantRangeCount = 1, .pPushConstantRanges = &(VkPushConstantRange){ VK_SHADER_STAGE_COMPUTE_BIT, 0, 8 } }, 0, &layout));
    VkShaderModule module;
    DO(vkCreateShaderModule(d, &(VkShaderModuleCreateInfo){ .sType = VK_STRUCTURE_TYPE_SHADER_MODULE_CREATE_INFO, .codeSize = shader_size, .pCode = shader }, 0, &module));
    VkPipeline pipeline;
    DO(vkCreateComputePipelines(d, 0, 1, &(VkComputePipelineCreateInfo){ .sType = VK_STRUCTURE_TYPE_COMPUTE_PIPELINE_CREATE_INFO, .layout = layout,
        .stage = { .sType = VK_STRUCTURE_TYPE_PIPELINE_SHADER_STAGE_CREATE_INFO, .stage = VK_SHADER_STAGE_COMPUTE_BIT, .module = module, .pName = "main" } }, 0, &pipeline));
    VkDescriptorPool pool;
    DO(vkCreateDescriptorPool(d, &(VkDescriptorPoolCreateInfo){ .sType = VK_STRUCTURE_TYPE_DESCRIPTOR_POOL_CREATE_INFO, .maxSets = 1, .poolSizeCount = 1,
        .pPoolSizes = &(VkDescriptorPoolSize){ VK_DESCRIPTOR_TYPE_STORAGE_BUFFER, 2 } }, 0, &pool));
    VkDescriptorSet set;
    DO(vkAllocateDescriptorSets(d, &(VkDescriptorSetAllocateInfo){ .sType = VK_STRUCTURE_TYPE_DESCRIPTOR_SET_ALLOCATE_INFO, .descriptorPool = pool, .descriptorSetCount = 1, .pSetLayouts = &sets }, &set));
    VkDescriptorBufferInfo views[2] = { { from.buffer, 0, size }, { to.buffer, 0, size } };
    VkWriteDescriptorSet writes[2];
    for (int i = 0; i < 2; i++) writes[i] = (VkWriteDescriptorSet){ .sType = VK_STRUCTURE_TYPE_WRITE_DESCRIPTOR_SET, .dstSet = set, .dstBinding = i,
        .descriptorCount = 1, .descriptorType = VK_DESCRIPTOR_TYPE_STORAGE_BUFFER, .pBufferInfo = &views[i] };
    vkUpdateDescriptorSets(d, 2, writes, 0, 0);

    VkCommandPool commands;
    DO(vkCreateCommandPool(d, &(VkCommandPoolCreateInfo){ .sType = VK_STRUCTURE_TYPE_COMMAND_POOL_CREATE_INFO, .flags = VK_COMMAND_POOL_CREATE_RESET_COMMAND_BUFFER_BIT }, 0, &commands));
    VkCommandBuffer c;
    DO(vkAllocateCommandBuffers(d, &(VkCommandBufferAllocateInfo){ .sType = VK_STRUCTURE_TYPE_COMMAND_BUFFER_ALLOCATE_INFO, .commandPool = commands, .commandBufferCount = 1 }, &c));
    VkFence done;
    DO(vkCreateFence(d, &(VkFenceCreateInfo){ .sType = VK_STRUCTURE_TYPE_FENCE_CREATE_INFO }, 0, &done));

    uint32_t seed = 12345u + 977u * (uint32_t)(uintptr_t)number;
    for (int r = 0; r < rounds; r++) {
        uint32_t start = seed;
        for (uint32_t i = 0; i < count; i++) given[i] = seed = seed * 1664525u + 1013904223u;
        uint32_t order[2] = { count, start ^ r };
        VkBufferCopy all = { 0, 0, size };
        VkMemoryBarrier wait = { .sType = VK_STRUCTURE_TYPE_MEMORY_BARRIER, .srcAccessMask = VK_ACCESS_MEMORY_WRITE_BIT, .dstAccessMask = VK_ACCESS_MEMORY_READ_BIT | VK_ACCESS_HOST_READ_BIT };
        VkPipelineStageFlags any = VK_PIPELINE_STAGE_ALL_COMMANDS_BIT;
        DO(vkBeginCommandBuffer(c, &(VkCommandBufferBeginInfo){ .sType = VK_STRUCTURE_TYPE_COMMAND_BUFFER_BEGIN_INFO }));
        vkCmdCopyBuffer(c, in.buffer, from.buffer, 1, &all);
        vkCmdPipelineBarrier(c, any, any, 0, 1, &wait, 0, 0, 0, 0);
        vkCmdBindPipeline(c, VK_PIPELINE_BIND_POINT_COMPUTE, pipeline);
        vkCmdBindDescriptorSets(c, VK_PIPELINE_BIND_POINT_COMPUTE, layout, 0, 1, &set, 0, 0);
        vkCmdPushConstants(c, layout, VK_SHADER_STAGE_COMPUTE_BIT, 0, 8, order);
        vkCmdDispatch(c, 1024, (count + 65535) / 65536, 1);
        vkCmdPipelineBarrier(c, any, any, 0, 1, &wait, 0, 0, 0, 0);
        vkCmdCopyBuffer(c, to.buffer, out.buffer, 1, &all);
        vkCmdPipelineBarrier(c, any, any | VK_PIPELINE_STAGE_HOST_BIT, 0, 1, &wait, 0, 0, 0, 0);
        DO(vkEndCommandBuffer(c));
        DO(vkQueueSubmit(queue, 1, &(VkSubmitInfo){ .sType = VK_STRUCTURE_TYPE_SUBMIT_INFO, .commandBufferCount = 1, .pCommandBuffers = &c }, done));
        DO(vkWaitForFences(d, 1, &done, 1, 60000000000ull));
        DO(vkResetFences(d, 1, &done));
        for (uint32_t i = 0; i < count; i++) {
            uint32_t right = mix(given[i], i, order[1]);
            if (got[i] != right) { fprintf(stderr, "round %d, word %u: %08x instead of %08x\n", r, i, got[i], right); exit(1); }
        }
    }
    vkDestroyFence(d, done, 0);
    vkDestroyCommandPool(d, commands, 0);
    vkDestroyDescriptorPool(d, pool, 0);
    vkDestroyPipeline(d, pipeline, 0);
    vkDestroyShaderModule(d, module, 0);
    vkDestroyPipelineLayout(d, layout, 0);
    vkDestroyDescriptorSetLayout(d, sets, 0);
    Place places[4] = { in, out, from, to };
    for (int i = 0; i < 4; i++) { vkDestroyBuffer(d, places[i].buffer, 0); vkFreeMemory(d, places[i].memory, 0); }
    vkDestroyDevice(d, 0);
    // Mesa's driver has something to do at the end of each thread that used it, so it has to stay loaded until then.
    return instance;
}

int main(int argc, char **argv) {
    if (argc != 5) return 64;
    FILE *f = fopen(argv[1], "rb");
    if (!f) { perror(argv[1]); return 66; }
    shader = malloc(1 << 20);
    shader_size = fread(shader, 1, 1 << 20, f);
    count = (uint32_t)atoi(argv[2]) << 18;
    rounds = atoi(argv[3]);
    int threads = atoi(argv[4]);
    if (threads < 1 || threads > 64) return 64;
    pthread_t all[64];
    for (int i = 0; i < threads; i++) pthread_create(&all[i], 0, work, (void *)(uintptr_t)i);
    for (int i = 0; i < threads; i++) {
        void *instance;
        pthread_join(all[i], &instance);
        vkDestroyInstance(instance, 0);
    }
    printf("right: %d MB, %d rounds, %d threads\n", atoi(argv[2]), rounds, threads);
}
