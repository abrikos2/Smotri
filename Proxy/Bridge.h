#pragma once
int SmotriXrayStart(const void *data, int length);
void SmotriXrayStop(void);
char *SmotriMediaOpen(const char *url, int port);
void SmotriMediaClose(const char *url);
