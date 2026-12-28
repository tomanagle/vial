// Fails to compile when the words of `pkg/gpu/words.blood` aren't those of the server any more.
#include <stdbool.h>
#include <stddef.h>
#include "render_protocol.h"
#include "virglrenderer.h"

#define SAME(what, number) _Static_assert((what) == (number), #what " isn't " #number " any more: see pkg/gpu/words.blood")
#define SIZE(name, number) SAME(sizeof(struct render_##name), number)
#define PLACE(name, field, number) SAME(offsetof(struct render_##name, field), number)

SAME(RENDER_SERVER_VERSION, 0);
SAME(VIRGL_RENDERER_VENUS | VIRGL_RENDERER_NO_VIRGL | VIRGL_RENDERER_THREAD_SYNC | VIRGL_RENDERER_ASYNC_FENCE_CB | VIRGL_RENDERER_RENDER_SERVER, 0x3c2);
SAME(RENDER_CLIENT_OP_INIT, 1);
SIZE(client_op_init_request, 8);
PLACE(client_op_init_request, flags, 4);
SAME(RENDER_CLIENT_OP_CREATE_CONTEXT, 3);
SIZE(client_op_create_context_request, 40);
PLACE(client_op_create_context_request, ctx_id, 4);
PLACE(client_op_create_context_request, ctx_name, 8);
SIZE(client_op_create_context_reply, 1);
SAME(RENDER_CLIENT_OP_DESTROY_CONTEXT, 4);
SIZE(client_op_destroy_context_request, 8);
PLACE(client_op_destroy_context_request, ctx_id, 4);

SAME(RENDER_CONTEXT_OP_INIT, 1);
SIZE(context_op_init_request, 16);
PLACE(context_op_init_request, flags, 4);
PLACE(context_op_init_request, shmem_size, 8);
SAME(RENDER_CONTEXT_OP_CREATE_RESOURCE, 2);
SIZE(context_op_create_resource_request, 32);
PLACE(context_op_create_resource_request, res_id, 4);
PLACE(context_op_create_resource_request, blob_id, 8);
PLACE(context_op_create_resource_request, blob_size, 16);
PLACE(context_op_create_resource_request, blob_flags, 24);
SIZE(context_op_create_resource_reply, 64);
PLACE(context_op_create_resource_reply, fd_type, 0);
PLACE(context_op_create_resource_reply, map_info, 4);
SAME(VIRGL_RESOURCE_FD_SHM, 2);
SAME(VIRGL_RENDERER_MAP_CACHE_MASK, 0xf);
SAME(RENDER_CONTEXT_OP_IMPORT_RESOURCE, 3);
SIZE(context_op_import_resource_request, 32);
PLACE(context_op_import_resource_request, res_id, 4);
PLACE(context_op_import_resource_request, fd_type, 8);
PLACE(context_op_import_resource_request, size, 16);
PLACE(context_op_import_resource_request, has_ahb, 24);
SAME(RENDER_CONTEXT_OP_DESTROY_RESOURCE, 4);
SIZE(context_op_destroy_resource_request, 8);
PLACE(context_op_destroy_resource_request, res_id, 4);
SAME(RENDER_CONTEXT_OP_SUBMIT_CMD, 5);
SIZE(context_op_submit_cmd_request, 264);
PLACE(context_op_submit_cmd_request, size, 4);
PLACE(context_op_submit_cmd_request, cmd, 8);
SAME(RENDER_CONTEXT_OP_SUBMIT_FENCE, 6);
SIZE(context_op_submit_fence_request, 16);
PLACE(context_op_submit_fence_request, flags, 4);
PLACE(context_op_submit_fence_request, ring_index, 8);
PLACE(context_op_submit_fence_request, seqno, 12);
SAME(VIRGL_RENDERER_FENCE_FLAG_MERGEABLE, 1);

int main(void) { return 0; }
