FROM alpine:3.24
RUN apk add --no-cache gcc musl-dev glslang vulkan-headers vulkan-loader-dev mesa-vulkan-virtio
COPY check.c mix.comp /
RUN glslangValidator -V -o /mix.spv /mix.comp && gcc -O2 -Wall -Werror -o /bin/check /check.c -lvulkan
