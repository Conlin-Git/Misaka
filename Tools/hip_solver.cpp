// Offline volume solve for the seat and thighs of the built-in trousers.
//   clang++ -O3 -std=c++17 Tools/hip_solver.cpp -framework Accelerate -o hip-solver
//   hip-solver job.bin out.bin threads
// Tools/bake_hips.py writes the job and reads the result. Lengths are in mm, in the
// bind pose of the pelvis. The cloth is embedded in a lattice of soft tissue that is
// held by the pelvis, the two thigh bones and the waistband. Projective dynamics
// with a rotation and a volume target keeps the volume of the standing pose while the hip folds.
#include <Accelerate/Accelerate.h>
#include <atomic>
#include <cmath>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <map>
#include <thread>
#include <tuple>
#include <vector>

struct V { double x = 0, y = 0, z = 0; };
static V operator+(V a, V b) { return {a.x+b.x, a.y+b.y, a.z+b.z}; }
static V operator-(V a, V b) { return {a.x-b.x, a.y-b.y, a.z-b.z}; }
static V operator*(V a, double s) { return {a.x*s, a.y*s, a.z*s}; }
static double dot(V a, V b) { return a.x*b.x+a.y*b.y+a.z*b.z; }
static V cross(V a, V b) { return {a.y*b.z-a.z*b.y, a.z*b.x-a.x*b.z, a.x*b.y-a.y*b.x}; }
static double len(V a) { return std::sqrt(dot(a, a)); }
struct M { double a[3][3]; };
struct Rigid { float m[12]; V at(V p) const { return {m[0]*p.x+m[1]*p.y+m[2]*p.z+m[3], m[4]*p.x+m[5]*p.y+m[6]*p.z+m[7], m[8]*p.x+m[9]*p.y+m[10]*p.z+m[11]}; } };

// F = U diag(s) V^T with proper rotations. The smallest value carries the sign.
static void svd(const M &F, M &U, double s[3], M &W) {
    double A[3][3];
    for (int i = 0; i < 3; i++) for (int j = 0; j < 3; j++) A[i][j] = F.a[0][i]*F.a[0][j]+F.a[1][i]*F.a[1][j]+F.a[2][i]*F.a[2][j];
    double Q[3][3] = {{1,0,0},{0,1,0},{0,0,1}};
    for (int sweep = 0; sweep < 8; sweep++) {
        double off = A[0][1]*A[0][1]+A[0][2]*A[0][2]+A[1][2]*A[1][2];
        if (off < 1e-20) break;
        for (int p = 0; p < 2; p++) for (int q = p+1; q < 3; q++) {
            if (std::fabs(A[p][q]) < 1e-14) continue;
            double th = (A[q][q]-A[p][p])/(2*A[p][q]);
            double t = (th >= 0 ? 1 : -1)/(std::fabs(th)+std::sqrt(th*th+1)), c = 1/std::sqrt(t*t+1), n = t*c;
            for (int k = 0; k < 3; k++) { double u = A[k][p], v = A[k][q]; A[k][p] = c*u-n*v; A[k][q] = n*u+c*v; }
            for (int k = 0; k < 3; k++) { double u = A[p][k], v = A[q][k]; A[p][k] = c*u-n*v; A[q][k] = n*u+c*v; }
            for (int k = 0; k < 3; k++) { double u = Q[k][p], v = Q[k][q]; Q[k][p] = c*u-n*v; Q[k][q] = n*u+c*v; }
        }
    }
    int o[3] = {0,1,2};
    if (A[o[0]][o[0]] < A[o[1]][o[1]]) std::swap(o[0], o[1]);
    if (A[o[0]][o[0]] < A[o[2]][o[2]]) std::swap(o[0], o[2]);
    if (A[o[1]][o[1]] < A[o[2]][o[2]]) std::swap(o[1], o[2]);
    V w[3], u[3];
    for (int k = 0; k < 2; k++) w[k] = {Q[0][o[k]], Q[1][o[k]], Q[2][o[k]]};
    w[2] = cross(w[0], w[1]);
    for (int k = 0; k < 3; k++) u[k] = {F.a[0][0]*w[k].x+F.a[0][1]*w[k].y+F.a[0][2]*w[k].z, F.a[1][0]*w[k].x+F.a[1][1]*w[k].y+F.a[1][2]*w[k].z, F.a[2][0]*w[k].x+F.a[2][1]*w[k].y+F.a[2][2]*w[k].z};
    s[0] = std::max(1e-9, len(u[0])); u[0] = u[0]*(1/s[0]);
    u[1] = u[1]-u[0]*dot(u[0], u[1]); s[1] = len(u[1]);
    if (s[1] < 1e-9) { u[1] = std::fabs(u[0].x) < .8 ? cross(u[0], {1,0,0}) : cross(u[0], {0,1,0}); u[1] = u[1]*(1/len(u[1])); }
    else u[1] = u[1]*(1/s[1]);
    V n = cross(u[0], u[1]); s[2] = dot(n, u[2]); u[2] = n;
    for (int k = 0; k < 3; k++) { U.a[0][k]=u[k].x; U.a[1][k]=u[k].y; U.a[2][k]=u[k].z; W.a[0][k]=w[k].x; W.a[1][k]=w[k].y; W.a[2][k]=w[k].z; }
}

// Nearest singular values with unit product.
static void unitVolume(const double s[3], double d[3]) {
    for (int k = 0; k < 3; k++) d[k] = std::max(s[k], .12);
    double lambda = 0;
    for (int it = 0; it < 6; it++) {
        double g[3] = {d[1]*d[2], d[0]*d[2], d[0]*d[1]}, C = d[0]*d[1]*d[2]-1, gg = g[0]*g[0]+g[1]*g[1]+g[2]*g[2];
        double b = 0; for (int k = 0; k < 3; k++) b += g[k]*(s[k]-d[k]);
        lambda = (C + b)/gg;
        for (int k = 0; k < 3; k++) d[k] = std::max(.12, s[k]-lambda*g[k]);
    }
}

struct Tet { int n[4]; double g[4][3], w; };
struct Pin { int node, kind; double w; };   // kind 0 pelvis, 1 left thigh, 2 right thigh, 3 centre seam
struct Hoop { int n[2][8]; double w[2][8], k, low, high; };
struct Turn { int n[24]; double w[24], limit; };

template <class T> static std::vector<T> read(FILE *f, size_t n) { std::vector<T> v(n); if (n && fread(v.data(), sizeof(T), n, f) != n) { fprintf(stderr, "short job file\n"); exit(1); } return v; }

int main(int argc, char **argv) {
    FILE *f = fopen(argv[1], "rb"); if (!f) return 1;
    // header: points, triangles of the closed surface, seat curve samples, poses, iterations
    auto head = read<int>(f, 7); auto cfg = read<float>(f, 36);
    int np = head[0], nt = head[1], nc = head[2], poses = head[3], iterations = head[4], nh = head[5], nb = head[6];
    auto pts = read<float>(f, np*3); auto side = read<int>(f, np); auto embed = read<int>(f, np);
    auto hoops = read<int>(f, nh*3); auto turns = read<int>(f, nb*4);
    auto tri = read<int>(f, nt*3); auto curve = read<float>(f, nc*2); auto bones = read<float>(f, 12);
    std::vector<Rigid> rig(poses*2); if (fread(rig.data(), sizeof(Rigid), poses*2, f) != size_t(poses*2)) return 1;
    fclose(f);
    double S = cfg[0], bottom = cfg[1], waist = cfg[2], wv = cfg[3], floorY = cfg[4], ax = cfg[5], az = cfg[6], cz = cfg[7];
    double coreX = cfg[8], coreY = cfg[9], coreZ = cfg[10], coreTop = cfg[11], femurR = cfg[12], femurTop = cfg[13], coreCZ = cfg[14];
    double hoopWeight = cfg[15], hoopSlack = cfg[16], cleftX = cfg[17], cleftTop = cfg[18], cleftLift = cfg[19], sitX = cfg[20], sitY = cfg[21], sitZ = cfg[22], sitR = cfg[23], bendWeight = cfg[24], warpTurn = cfg[25], hoopTurn = cfg[26], cleftHold = cfg[27], cleftDepth = cfg[28];
    V sit0{sitX, sitY, sitZ}, sit1{cfg[29], cfg[30], cfg[31]}; double warpWeight = cfg[32], warpLow = cfg[33], flexFrom = cfg[34], flexTo = cfg[35];
    auto P = [&](int i) { return V{pts[3*i], pts[3*i+1], pts[3*i+2]}; };
    auto hip = [&](int s) { return V{bones[6*s], bones[6*s+1], bones[6*s+2]}; };
    auto knee = [&](int s) { return V{bones[6*s+3], bones[6*s+4], bones[6*s+5]}; };
    auto crotch = [&](double z) {
        if (z <= curve[0]) return double(curve[1]);
        for (int i = 1; i < nc; i++) if (z <= curve[2*i]) { double t = (z-curve[2*i-2])/(curve[2*i]-curve[2*i-2]); return curve[2*i-1]+t*(curve[2*i+1]-curve[2*i-1]); }
        return double(curve[2*nc-1]);
    };
    auto toSeat = [&](V p) { V d = sit1-sit0; double t = std::min(1., std::max(0., dot(p-sit0, d)/dot(d, d))); return len(p-sit0-d*t); };
    // As both thighs come up, the join between the legs rises with them instead of hanging below.
    auto seam = [&](V p, double f) {
        double up = std::min(1., std::max(0., (cleftTop-p.y)/(cleftTop-606))), back = std::min(1., std::max(0., (-40-p.z)/30));
        return p+V{0, cleftLift*f*up*(1-.5*back), cleftDepth*f*back*std::min(1., std::max(0., (cleftTop+16-p.y)/30))};
    };
    auto winding = [&](V c) {
        double w = 0;
        for (int t = 0; t < nt; t++) {
            V a = P(tri[3*t])-c, b = P(tri[3*t+1])-c, d = P(tri[3*t+2])-c;
            double la = len(a), lb = len(b), ld = len(d);
            w += std::atan2(dot(a, cross(b, d)), la*lb*ld+dot(a,b)*ld+dot(b,d)*la+dot(d,a)*lb);
        }
        return w/(2*M_PI);
    };
    typedef std::tuple<int,int,int> Cell;
    std::map<Cell, bool> cells;
    auto cellOf = [&](V p, int s) { int i = int(std::floor(p.x/S)); if (s == 0) i = std::max(i, 0); if (s == 1) i = std::min(i, -1); return Cell(i, int(std::floor(p.y/S)), int(std::floor(p.z/S))); };
    {
        std::vector<Cell> todo;
        for (int i = -16; i < 16; i++) for (int j = int(std::floor(bottom/S)); j <= int(std::floor((waist+22)/S)); j++) for (int k = -14; k < 12; k++) todo.push_back({i,j,k});
        std::vector<char> in(todo.size()); std::atomic<size_t> next{0}; std::vector<std::thread> pool;
        for (int t = 0; t < atoi(argv[3]); t++) pool.emplace_back([&] { for (size_t q; (q = next++) < todo.size();) { auto [i,j,k] = todo[q]; in[q] = std::fabs(winding({(i+.5)*S,(j+.5)*S,(k+.5)*S})) > .5; } });
        for (auto &t : pool) t.join();
        for (size_t q = 0; q < todo.size(); q++) if (in[q]) cells[todo[q]] = true;
        for (int i = 0; i < np; i++) if (embed[i]) { auto c = cellOf(P(i), side[i]); if (!cells.count(c)) cells[c] = false; }
    }
    std::map<std::tuple<int,int,int,int>, int> ids; std::vector<V> rest; std::vector<int> leg;
    auto node = [&](int i, int j, int k, int s) {
        int dup = i == 0 && j*S < crotch(k*S)-S ? s : 0;
        auto key = std::make_tuple(i,j,k,dup); auto it = ids.find(key);
        if (it != ids.end()) return it->second;
        int n = int(rest.size()); ids[key] = n; rest.push_back({i*S, j*S, k*S}); leg.push_back(s); return n;
    };
    std::vector<Tet> tets; std::map<Cell, std::array<int,8>> corner;
    for (auto &[c, inside] : cells) {
        auto [i,j,k] = c; int s = i < 0 ? 1 : 0; std::array<int,8> n;
        for (int q = 0; q < 8; q++) n[q] = node(i+(q&1), j+((q>>1)&1), k+((q>>2)&1), s);
        corner[c] = n;
        static const int even[5][4] = {{0,1,2,4},{3,2,1,7},{5,4,7,1},{6,7,4,2},{1,2,4,7}}, odd[5][4] = {{1,0,5,3},{2,3,6,0},{4,5,0,6},{7,6,3,5},{0,3,5,6}};
        for (int t = 0; t < 5; t++) {
            Tet e; for (int q = 0; q < 4; q++) e.n[q] = n[((i+j+k)&1) ? odd[t][q] : even[t][q]];
            V a = rest[e.n[1]]-rest[e.n[0]], b = rest[e.n[2]]-rest[e.n[0]], d = rest[e.n[3]]-rest[e.n[0]];
            double vol = dot(a, cross(b, d)); if (vol < 0) { std::swap(e.n[2], e.n[3]); std::swap(b, d); vol = -vol; }
            V r1 = cross(b, d)*(1/vol), r2 = cross(d, a)*(1/vol), r3 = cross(a, b)*(1/vol), r0 = (r1+r2+r3)*-1;
            V r[4] = {r0, r1, r2, r3};
            for (int q = 0; q < 4; q++) { e.g[q][0] = r[q].x; e.g[q][1] = r[q].y; e.g[q][2] = r[q].z; }
            e.w = vol/6*(inside ? 1 : .35); tets.push_back(e);
        }
    }
    int N = int(rest.size());
    std::vector<Pin> pins; std::vector<char> contact(N, 0); std::vector<int> held(N, -1);
    for (int i = 0; i < N; i++) {
        V p = rest[i]; int s = p.x >= 0 ? 0 : 1; if (p.x == 0) s = leg[i];
        V h = hip(s), kn = knee(s), dir = kn-h; double t = dot(p-h, dir)/dot(dir, dir); double r = len(p-h-dir*t);
        double q = (p.x/coreX)*(p.x/coreX)+((p.y-coreTop)/coreY)*((p.y-coreTop)/coreY)+((p.z-coreCZ)/coreZ)*((p.z-coreCZ)/coreZ);
        if (p.y >= waist) held[i] = 0;
        else if (p.y <= bottom+4*S) held[i] = 1+s;
        else if (p.y < femurTop && r < femurR) held[i] = 1+s;
        else if (q < 1 && (std::fabs(p.x) > 1.5*S || p.y > 668)) held[i] = 0;
        else if (toSeat({std::fabs(p.x), p.y, p.z}) < sitR) held[i] = 0;
        else if (cleftLift > 0 && std::fabs(p.x) < cleftX && p.y < cleftTop && p.y >= crotch(p.z)-S && p.z > -90 && p.z < 16) held[i] = 3;
        if (held[i] >= 0) pins.push_back({i, held[i], (held[i] == 3 ? cleftHold : 40.)*S});
        else if (p.z > -20 && p.y > 520) contact[i] = 1;
    }
    // Assemble and factor the constant system once.
    std::map<std::pair<int,int>, double> A;
    for (auto &e : tets) for (int a = 0; a < 4; a++) for (int b = 0; b < 4; b++) if (e.n[a] >= e.n[b]) {
        double d = 0; for (int q = 0; q < 3; q++) d += e.g[a][q]*e.g[b][q];
        A[{e.n[b], e.n[a]}] += e.w*(1+wv)*d;
    }
    for (auto &p : pins) A[{p.node, p.node}] += p.w;
    double wc = .8*S;
    // Denim hardly gives across the grain: a hoop edge may shorten but not grow. Along the
    // grain in front it may not be crushed, so a deep crease spreads down the thigh.
    auto place = [&](int i, int n[8], double w[8]) {
        V p = P(i); auto c = cellOf(p, side[i]); auto &e = corner.at(c); auto [ci,cj,ck] = c; double u = p.x/S-ci, v = p.y/S-cj, z = p.z/S-ck;
        for (int q = 0; q < 8; q++) { n[q] = e[q]; w[q] = ((q&1)?u:1-u)*((q&2)?v:1-v)*((q&4)?z:1-z); }
    };
    std::vector<Hoop> hoop(nh);
    for (int i = 0; i < nh; i++) {
        for (int e = 0; e < 2; e++) place(hoops[3*i+e], hoop[i].n[e], hoop[i].w[e]);
        double rest = len(P(hoops[3*i])-P(hoops[3*i+1])); bool warp = hoops[3*i+2];
        double wh = hoop[i].k = (warp ? warpWeight : hoopWeight)*S;
        hoop[i].low = warp ? rest*warpLow : 0; hoop[i].high = warp ? 1e9 : rest*hoopSlack;
        for (int a = 0; a < 16; a++) for (int b = 0; b < 16; b++) {
            int m = hoop[i].n[a/8][a%8], n = hoop[i].n[b/8][b%8];
            if (m >= n) A[{n, m}] += wh*hoop[i].w[a/8][a%8]*hoop[i].w[b/8][b%8]*(a/8 == b/8 ? 1 : -1);
        }
    }
    for (int i = 0; i < N; i++) if (contact[i]) A[{i,i}] += wc;
    // Heavy cloth bridges a hollow instead of following it. Limit the change of direction
    // between neighbouring rows and columns, leaving the centre back seam free to sink in.
    std::vector<Turn> turn(nb); double wb = bendWeight*S*S*S;
    for (int i = 0; i < nb; i++) {
        const int *t = &turns[4*i]; V a = P(t[0]), m = P(t[1]), c = P(t[2]); double p = 1/len(a-m), q = 1/len(c-m);
        double k[3] = {p, -p-q, q};
        for (int e = 0; e < 3; e++) { double w[8]; place(t[e], &turn[i].n[8*e], w); for (int j = 0; j < 8; j++) turn[i].w[8*e+j] = w[j]*k[e]; }
        double rest = len((a-m)*p+(c-m)*q);
        turn[i].limit = std::max(rest*1.05, (t[3] ? hoopTurn : warpTurn)*.5*(1/p+1/q));
        for (int a1 = 0; a1 < 24; a1++) for (int b1 = 0; b1 < 24; b1++) if (turn[i].n[a1] >= turn[i].n[b1]) A[{turn[i].n[b1], turn[i].n[a1]}] += wb*turn[i].w[a1]*turn[i].w[b1];
    }
    std::vector<long> start(N+1); std::vector<int> row; std::vector<double> val;
    { int c = -1; for (auto &[key, v] : A) { while (c < key.first) start[++c] = long(row.size()); row.push_back(key.second); val.push_back(v); } while (c < N) start[++c] = long(row.size()); }
    SparseMatrix_Double mat; memset(&mat, 0, sizeof mat);
    mat.structure.rowCount = mat.structure.columnCount = N; mat.structure.columnStarts = start.data(); mat.structure.rowIndices = row.data();
    mat.structure.attributes.kind = SparseSymmetric; mat.structure.attributes.triangle = SparseLowerTriangle; mat.structure.blockSize = 1; mat.data = val.data();
    auto factor = SparseFactor(SparseFactorizationCholesky, mat);
    if (factor.status != SparseStatusOK) { fprintf(stderr, "factorization failed\n"); return 1; }
    fprintf(stderr, "%d cells, %d nodes, %zu tets, %zu held\n", int(cells.size()), N, tets.size(), pins.size());

    std::vector<float> out(size_t(poses)*np*3); std::vector<float> quality(poses*3);
    std::atomic<int> next{0}; std::vector<std::thread> pool;
    for (int th = 0; th < atoi(argv[3]); th++) pool.emplace_back([&] {
        std::vector<V> x(N), prev(N); std::vector<double> b(3*N), sol(3*N); std::vector<char> work(factor.solveWorkspaceRequiredStatic+3*factor.solveWorkspaceRequiredPerRHS+64);
        for (int job; (job = next++) < poses;) {
            const Rigid *R = &rig[2*job];
            // Start from a wide, smooth blend. It is already free of the sharp fold of linear skinning.
            for (int i = 0; i < N; i++) {
                V p = rest[i]; int s = p.x > 0 ? 0 : p.x < 0 ? 1 : leg[i];
                double t = std::min(1., std::max(0., (712-p.y)/130)); t = t*t*(3-2*t);
                V a = p*(1-t)+R[s].at(p)*t;
                if (p.x == 0 && p.y >= crotch(p.z)-S) a = p*(1-t)+(R[0].at(p)+R[1].at(p))*(.5*t);
                x[i] = held[i] == 0 || held[i] == 3 ? p : held[i] > 0 ? R[held[i]-1].at(p) : a;
            }
            double moved = 0, stretch = 0, bend[2];
            for (int s = 0; s < 2; s++) bend[s] = std::acos(std::max(-1., std::min(1., double(R[s].m[5]))));
            double flex = std::min(1., std::max(0., (std::min(bend[0], bend[1])-flexFrom)/(flexTo-flexFrom))); flex = flex*flex*(3-2*flex);
            // The seam only takes a load once both hips are bent. Otherwise it follows the cloth.
            double hold = std::min(1., flex*3);
            for (int it = 0; it < iterations; it++) {
                std::fill(b.begin(), b.end(), 0); stretch = 0;
                for (auto &e : tets) {
                    M F, U, W; double s[3], d[3];
                    for (int r = 0; r < 3; r++) for (int c = 0; c < 3; c++) F.a[r][c] = 0;
                    for (int q = 0; q < 4; q++) { V p = x[e.n[q]]; for (int c = 0; c < 3; c++) { F.a[0][c] += p.x*e.g[q][c]; F.a[1][c] += p.y*e.g[q][c]; F.a[2][c] += p.z*e.g[q][c]; } }
                    svd(F, U, s, W); unitVolume(s, d); stretch = std::max(stretch, s[0]);
                    double k[3]; for (int q = 0; q < 3; q++) k[q] = (1+wv*d[q])*e.w;
                    double T[3][3];
                    for (int r = 0; r < 3; r++) for (int c = 0; c < 3; c++) T[r][c] = U.a[r][0]*k[0]*W.a[c][0]+U.a[r][1]*k[1]*W.a[c][1]+U.a[r][2]*k[2]*W.a[c][2];
                    for (int q = 0; q < 4; q++) for (int r = 0; r < 3; r++) b[r*N+e.n[q]] += T[r][0]*e.g[q][0]+T[r][1]*e.g[q][1]+T[r][2]*e.g[q][2];
                }
                for (auto &h : hoop) {
                    V d; for (int e = 0; e < 2; e++) for (int q = 0; q < 8; q++) d = d+x[h.n[e][q]]*(e ? -h.w[e][q] : h.w[e][q]);
                    double l = len(d), wh = h.k; if (l > h.high) d = d*(h.high/l); else if (l < h.low && l > 1e-6) d = d*(h.low/l);
                    for (int e = 0; e < 2; e++) for (int q = 0; q < 8; q++) { double k = wh*(e ? -h.w[e][q] : h.w[e][q]); int n = h.n[e][q]; b[n] += k*d.x; b[N+n] += k*d.y; b[2*N+n] += k*d.z; }
                }
                for (auto &h : turn) {
                    V d; for (int q = 0; q < 24; q++) d = d+x[h.n[q]]*h.w[q];
                    double l = len(d); if (l > h.limit) d = d*(h.limit/l);
                    for (int q = 0; q < 24; q++) { double k = wb*h.w[q]; int n = h.n[q]; b[n] += k*d.x; b[N+n] += k*d.y; b[2*N+n] += k*d.z; }
                }
                for (auto &p : pins) { V t = p.kind == 0 ? rest[p.node] : p.kind == 3 ? x[p.node]*(1-hold)+seam(rest[p.node], flex)*hold : R[p.kind-1].at(rest[p.node]); b[p.node] += p.w*t.x; b[N+p.node] += p.w*t.y; b[2*N+p.node] += p.w*t.z; }
                for (int i = 0; i < N; i++) if (contact[i]) {
                    // The belly and the waistband are firm. A lifted thigh goes in front of them or stays below.
                    V p = x[i]; double ex = p.x/ax, ez = (p.z-cz)/az, r = std::sqrt(ex*ex+ez*ez);
                    if (p.y > floorY && r < 1) {
                        double up = p.y-floorY, outward = (1-r)*(r > 1e-6 ? len({p.x, 0, p.z-cz})/r : ax);
                        if (up < outward*1.0) p.y = floorY; else { p.x = p.x/std::max(r,1e-6); p.z = cz+(p.z-cz)/std::max(r,1e-6); }
                    }
                    b[i] += wc*p.x; b[N+i] += wc*p.y; b[2*N+i] += wc*p.z;
                }
                DenseMatrix_Double B{N, 3, N, SparseAttributes_t(), b.data()}, X{N, 3, N, SparseAttributes_t(), sol.data()};
                SparseSolve(factor, B, X, work.data());
                moved = 0;
                // Mild over-relaxation shortens the long tail of the iteration.
                double omega = it > 8 && it < iterations-6 ? 1.55 : 1;
                for (int i = 0; i < N; i++) { V n{sol[i], sol[N+i], sol[2*N+i]}, d = n-x[i]; moved = std::max(moved, len(d)); x[i] = x[i]+d*omega; }
            }
            quality[3*job] = float(moved); quality[3*job+1] = float(stretch);
            float *o = &out[size_t(job)*np*3];
            for (int i = 0; i < np; i++) {
                V p = P(i), r = p;
                if (embed[i]) {
                    auto c = cellOf(p, side[i]); auto &n = corner.at(c); auto [ci,cj,ck] = c;
                    double u = p.x/S-ci, v = p.y/S-cj, w = p.z/S-ck; r = {0,0,0};
                    for (int q = 0; q < 8; q++) r = r+x[n[q]]*(((q&1)?u:1-u)*((q&2)?v:1-v)*((q&4)?w:1-w));
                }
                o[3*i] = float(r.x); o[3*i+1] = float(r.y); o[3*i+2] = float(r.z);
            }
        }
    });
    for (auto &t : pool) t.join();
    f = fopen(argv[2], "wb"); fwrite(out.data(), 4, out.size(), f); fwrite(quality.data(), 4, quality.size(), f); fclose(f);
}
