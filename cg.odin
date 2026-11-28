package ozone

// Preconditioned conjugate gradients (Hestenes & Stiefel 1952) with a
// Jacobi (diagonal) preconditioner. The fallback for systems too large to
// factor in memory, and a cross-check for the direct solver in the tests.
// Converges for symmetric positive definite matrices.

import "core:math"

// Solves A x = b starting from x; returns iterations used and the final
// relative residual |b - A x| / |b|.
pcg_solve :: proc(a: Sym_Matrix, b, x: []f64, tolerance := 1e-10, max_iterations := 10_000) -> (iterations: int, residual: f64) {
	n := a.n
	r := make([]f64, n); defer delete(r)
	z := make([]f64, n); defer delete(z)
	p := make([]f64, n); defer delete(p)
	ap := make([]f64, n); defer delete(ap)
	inv_diag := make([]f64, n); defer delete(inv_diag)
	for j in 0 ..< n {
		inv_diag[j] = 1
		for q in a.col_ptr[j] ..< a.col_ptr[j + 1] do if int(a.row_idx[q]) == j && a.values[q] != 0 do inv_diag[j] = 1 / a.values[q]
	}
	dot :: proc(u, v: []f64) -> f64 {
		s: f64
		for i in 0 ..< len(u) do s += u[i] * v[i]
		return s
	}
	sym_mul(a, x, ap)
	for i in 0 ..< n do r[i] = b[i] - ap[i]
	b_norm := math.sqrt(dot(b, b))
	if b_norm == 0 do b_norm = 1
	for i in 0 ..< n { z[i] = r[i] * inv_diag[i]; p[i] = z[i] }
	rz := dot(r, z)
	for it in 0 ..< max_iterations {
		residual = math.sqrt(dot(r, r)) / b_norm
		if residual <= tolerance do return it, residual
		sym_mul(a, p, ap)
		alpha := rz / dot(p, ap)
		for i in 0 ..< n { x[i] += alpha * p[i]; r[i] -= alpha * ap[i] }
		for i in 0 ..< n do z[i] = r[i] * inv_diag[i]
		rz_new := dot(r, z)
		beta := rz_new / rz
		rz = rz_new
		for i in 0 ..< n do p[i] = z[i] + beta * p[i]
		iterations = it + 1
	}
	residual = math.sqrt(dot(r, r)) / b_norm
	return
}
