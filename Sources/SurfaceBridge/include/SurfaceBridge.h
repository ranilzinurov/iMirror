#pragma once
#include <CoreVideo/CoreVideo.h>
#include <mach/mach.h>

mach_port_t IMOpenSurfaceChannel(const char *name);
void IMCloseSurfaceChannel(mach_port_t port);
CVPixelBufferRef IMReceivePixel(mach_port_t port, pid_t sender, unsigned timeoutMS) CF_RETURNS_RETAINED;
