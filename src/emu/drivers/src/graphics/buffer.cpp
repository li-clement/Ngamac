#include <drivers/graphics/backend/ogl/buffer_ogl.h>
#ifdef EKA2L1_HAS_METAL
#include <drivers/graphics/backend/metal/buffer_metal.h>
#endif
#include <drivers/graphics/buffer.h>
#include <drivers/graphics/graphics.h>

namespace eka2l1::drivers {
    std::unique_ptr<buffer> make_buffer(graphics_driver *driver) {
        switch (driver->get_current_api()) {
        case graphic_api::opengl: {
            return std::make_unique<ogl_buffer>();
        }

#ifdef EKA2L1_HAS_METAL
        case graphic_api::metal: {
            return std::make_unique<metal_buffer>();
        }
#endif

        default:
            break;
        }

        return nullptr;
    }
}