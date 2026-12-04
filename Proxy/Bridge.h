#pragma once
int SmotriXrayStart(const void *data, int length);
void SmotriXrayStop(void);
char *SmotriMediaOpen(const char *url, int port, int node);
void SmotriMediaClose(const char *url);
char *SmotriCVHGet(const char *url, const char *referer, int node, int *status);
