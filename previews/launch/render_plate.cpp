// Build: c++ -O2 -std=c++17 render_plate.cpp -o render_plate -lEGL -lGLESv2
// render-crossing.sh builds this utility, uploads the source plate and encodes the 30 fps insert.
#include <EGL/egl.h>
#include <EGL/eglext.h>
#include <GLES3/gl3.h>
#include <cstdio>
#include <cstdlib>
#include <fstream>
#include <iterator>
#include <stdexcept>
#include <string>
#include <vector>

void check(bool ok, const char* message) {
    if (!ok) throw std::runtime_error(message);
}

GLuint shader(GLenum type, const std::string& source) {
    GLuint id = glCreateShader(type);
    const char* data = source.c_str();
    glShaderSource(id, 1, &data, nullptr);
    glCompileShader(id);
    GLint success;
    glGetShaderiv(id, GL_COMPILE_STATUS, &success);
    if (!success) {
        char log[8192];
        glGetShaderInfoLog(id, sizeof log, nullptr, log);
        throw std::runtime_error(log);
    }
    return id;
}

int main(int argc, char** argv) try {
    check(argc == 4 || argc == 6, "expected shader path, first frame, frame count, optionally PPM plate and frame rate");
    const int width = 1280, height = 720;
    // The device platform creates an off-screen context without a desktop or window.
    auto devices = reinterpret_cast<PFNEGLQUERYDEVICESEXTPROC>(eglGetProcAddress("eglQueryDevicesEXT"));
    auto platform = reinterpret_cast<PFNEGLGETPLATFORMDISPLAYEXTPROC>(eglGetProcAddress("eglGetPlatformDisplayEXT"));
    check(devices && platform, "EGL device extension unavailable");
    EGLDeviceEXT candidates[16];
    EGLint count;
    check(devices(16, candidates, &count), "could not enumerate EGL devices");
    EGLDisplay display = EGL_NO_DISPLAY;
    for (int index = 0; index < count; ++index) {
        auto candidate = platform(EGL_PLATFORM_DEVICE_EXT, candidates[index], nullptr);
        if (candidate != EGL_NO_DISPLAY && eglInitialize(candidate, nullptr, nullptr)) {
            display = candidate;
            break;
        }
    }
    check(display != EGL_NO_DISPLAY, "could not initialize offscreen EGL");
    EGLint attrs[] = {EGL_SURFACE_TYPE,EGL_PBUFFER_BIT,EGL_RENDERABLE_TYPE,EGL_OPENGL_ES3_BIT,
        EGL_RED_SIZE,8,EGL_GREEN_SIZE,8,EGL_BLUE_SIZE,8,EGL_ALPHA_SIZE,8,EGL_NONE};
    EGLConfig config;
    check(eglChooseConfig(display,attrs,&config,1,&count) && count, "could not choose EGL config");
    EGLint size[] = {EGL_WIDTH,width,EGL_HEIGHT,height,EGL_NONE};
    EGLint version[] = {EGL_CONTEXT_CLIENT_VERSION,3,EGL_NONE};
    eglBindAPI(EGL_OPENGL_ES_API);
    auto surface = eglCreatePbufferSurface(display,config,size);
    auto context = eglCreateContext(display,config,EGL_NO_CONTEXT,version);
    check(eglMakeCurrent(display,surface,surface,context), "could not activate EGL context");
    std::fprintf(stderr,"Rendering on %s\n",glGetString(GL_RENDERER));
    std::ifstream input(argv[1]);
    check(input.good(), "fragment shader could not be opened");
    const std::string source{std::istreambuf_iterator<char>(input),std::istreambuf_iterator<char>()};
    GLuint program = glCreateProgram();
    glAttachShader(program,shader(GL_VERTEX_SHADER,R"(#version 300 es
    void main() {
        vec2 corner = vec2((gl_VertexID << 1) & 2,gl_VertexID & 2);
        gl_Position = vec4(corner * 2.0 - 1.0,0,1);
    })"));
    glAttachShader(program,shader(GL_FRAGMENT_SHADER,source));
    glLinkProgram(program);
    GLint linked;
    glGetProgramiv(program,GL_LINK_STATUS,&linked);
    check(linked,"shader program did not link");
    glUseProgram(program);
    float fps = 24.0f;
    if (argc == 6) {
        std::ifstream file(argv[4], std::ios::binary);
        std::string magic;
        int imageWidth, imageHeight, peak;
        file >> magic >> imageWidth >> imageHeight >> peak;
        check(file && magic == "P6" && peak == 255 && imageWidth > 0 && imageHeight > 0, "expected binary RGB PPM plate");
        file.get();
        std::vector<unsigned char> pixels(static_cast<size_t>(imageWidth) * imageHeight * 3);
        file.read(reinterpret_cast<char*>(pixels.data()), pixels.size());
        check(static_cast<bool>(file), "incomplete PPM plate");
        GLuint texture;
        glGenTextures(1, &texture);
        glBindTexture(GL_TEXTURE_2D, texture);
        glPixelStorei(GL_UNPACK_ALIGNMENT, 1);
        glTexImage2D(GL_TEXTURE_2D, 0, GL_RGB8, imageWidth, imageHeight, 0, GL_RGB, GL_UNSIGNED_BYTE, pixels.data());
        glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MIN_FILTER, GL_LINEAR_MIPMAP_LINEAR);
        glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MAG_FILTER, GL_LINEAR);
        glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_WRAP_S, GL_CLAMP_TO_EDGE);
        glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_WRAP_T, GL_CLAMP_TO_EDGE);
        glGenerateMipmap(GL_TEXTURE_2D);
        glUniform1i(glGetUniformLocation(program, "plate"), 0);
        fps = std::stof(argv[5]);
        check(fps > 0, "frame rate must be positive");
    }
    glViewport(0,0,width,height);
    GLint time = glGetUniformLocation(program,"filmTime");
    std::vector<unsigned char> rgba(width*height*4),rgb(width*height*3);
    const int first = std::stoi(argv[2]), frames = std::stoi(argv[3]);
    for (int frame = first; frame < first+frames; ++frame) {
        glUniform1f(time,frame/fps);
        glDrawArrays(GL_TRIANGLES,0,3);
        glReadPixels(0,0,width,height,GL_RGBA,GL_UNSIGNED_BYTE,rgba.data());
        for (int pixel=0; pixel<width*height; ++pixel)
            for (int channel=0; channel<3; ++channel) rgb[3*pixel+channel]=rgba[4*pixel+channel];
        check(std::fwrite(rgb.data(),1,rgb.size(),stdout)==rgb.size(),"frame write failed");
        if ((frame-first)%24==0) std::fprintf(stderr,"Frame %d\n",frame);
    }
    eglTerminate(display);
    return 0;
} catch (const std::exception& e) {
    std::fprintf(stderr,"%s\n",e.what());
    return 1;
}
