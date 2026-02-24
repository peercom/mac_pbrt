import numpy as np

M = np.array([
    [-0.00561587, -0.488405, -0.872599, -0],
    [-0, 0.872613, -0.488413, -0],
    [-0.999984, 0.00273835, 0.00489243, -0],
    [-0.0423531, -2.39555, 27.8941, 1]
])

print("M:\n", M.round(4))
try:
    Minv = np.linalg.inv(M)
    print("Minv:\n", Minv.round(4))
except:
    print("Singular")
