#include "Bridge.h"
int main(void) {
    const char config[] = "{\"log\":{\"loglevel\":\"none\"},\"outbounds\":[{\"protocol\":\"blackhole\"}]}";
    if (!SmotriXrayStart("{", 1)) return 1;
    for (int i = 0; i < 2; ++i) {
        if (SmotriXrayStart(config, sizeof(config)-1)) return 2;
        if (!SmotriXrayStart(config, sizeof(config)-1)) return 3;
        SmotriXrayStop();
        SmotriXrayStop();
    }
    return 0;
}
