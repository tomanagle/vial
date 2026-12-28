#include <math.h>
#include <stdio.h>

int main() {
    static double a[400][400], b[400][400], c[400][400];
    for (int i = 0; i < 400; i++)
        for (int j = 0; j < 400; j++) a[i][j] = i + j, b[i][j] = i - j;
    for (int r = 0; r < 6; r++)
        for (int i = 0; i < 400; i++)
            for (int j = 0; j < 400; j++) {
                double s = 0;
                for (int k = 0; k < 400; k++) s += a[i][k] * b[k][j];
                c[i][j] += s;
            }
    double t = 0;
    for (int i = 1; i < 20000000; i++) t += sin(i) / i;
    printf("%f %f\n", c[3][4], t);
    return 0;
}
