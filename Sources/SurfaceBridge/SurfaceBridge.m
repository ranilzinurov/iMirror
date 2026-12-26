#import "SurfaceBridge.h"
#import <Foundation/Foundation.h>
#if !__has_feature(objc_arc)
#error "Surface leases require ARC"
#endif
#import <IOSurface/IOSurface.h>
#import <servers/bootstrap.h>
#import <bsm/libbsm.h>

mach_port_t IMOpenSurfaceChannel(const char *name) {
    mach_port_t port = MACH_PORT_NULL;
    mach_port_limits_t limits = { .mpl_qlimit = 1 };
    if (strlen(name) >= BOOTSTRAP_MAX_NAME_LEN ||
        mach_port_allocate(mach_task_self(), MACH_PORT_RIGHT_RECEIVE, &port)) return MACH_PORT_NULL;
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
    if (mach_port_set_attributes(mach_task_self(), port, MACH_PORT_LIMITS_INFO,
                                 (mach_port_info_t)&limits, MACH_PORT_LIMITS_INFO_COUNT) ||
        mach_port_insert_right(mach_task_self(),port,port,MACH_MSG_TYPE_MAKE_SEND) ||
        bootstrap_register(bootstrap_port,(char *)name,port)) {
        mach_port_destroy(mach_task_self(),port);
        return MACH_PORT_NULL;
    }
#pragma clang diagnostic pop
    return port;
}

void IMCloseSurfaceChannel(mach_port_t port) {
    mach_port_destruct(mach_task_self(),port,-1,0);
}

// Retain the surface send right until the last consumer (including Metal)
// releases its pixel buffer. A live right pins the decoder pool slot.
@interface IMFrameLease : NSObject
@property mach_port_t port;
@end
@implementation IMFrameLease
- (void)dealloc { mach_port_deallocate(mach_task_self(), _port); }
@end

typedef struct {
    mach_msg_header_t header;
    mach_msg_body_t body;
    mach_msg_port_descriptor_t surface;
    uint32_t matrix;
} IMFrame;

CVPixelBufferRef IMReceivePixel(mach_port_t port, pid_t sender, unsigned timeoutMS) {
    struct { IMFrame frame; mach_msg_audit_trailer_t trailer; } msg = {0};
    IMFrame *f = &msg.frame;
    mach_msg_option_t flags = MACH_RCV_MSG | MACH_RCV_TIMEOUT |
        MACH_RCV_TRAILER_TYPE(MACH_MSG_TRAILER_FORMAT_0) |
        MACH_RCV_TRAILER_ELEMENTS(MACH_RCV_TRAILER_AUDIT);
    if (mach_msg(&f->header,flags,0,sizeof(msg),port,timeoutMS,MACH_PORT_NULL)) return NULL;
    if (f->header.msgh_id != 0x494d01 || f->header.msgh_size != sizeof(IMFrame) ||
        !(f->header.msgh_bits & MACH_MSGH_BITS_COMPLEX) || f->header.msgh_remote_port ||
        f->body.msgh_descriptor_count != 1 || f->surface.type != MACH_MSG_PORT_DESCRIPTOR ||
        f->surface.disposition != MACH_MSG_TYPE_PORT_SEND ||
        msg.trailer.msgh_trailer_size < sizeof(mach_msg_audit_trailer_t) ||
        audit_token_to_pid(msg.trailer.msgh_audit) != sender) {
        mach_msg_destroy(&f->header);
        return NULL;
    }
    IMFrameLease *lease = [IMFrameLease new];
    lease.port = f->surface.name;
    IOSurfaceRef surface = IOSurfaceLookupFromMachPort(lease.port);
    if (!surface) return NULL;
    CVPixelBufferRef pixel = NULL;
    CVPixelBufferCreateWithIOSurface(NULL,surface,NULL,&pixel);
    CFRelease(surface);
    if (pixel) {
        CVBufferSetAttachment(pixel,CFSTR("iMirror.surfaceLease"),(__bridge CFTypeRef)lease,kCVAttachmentMode_ShouldNotPropagate);
        if (f->matrix) CVBufferSetAttachment(pixel,kCVImageBufferYCbCrMatrixKey,
            f->matrix == 709 ? kCVImageBufferYCbCrMatrix_ITU_R_709_2 : kCVImageBufferYCbCrMatrix_ITU_R_601_4,
            kCVAttachmentMode_ShouldPropagate);
    }
    return pixel;
}
