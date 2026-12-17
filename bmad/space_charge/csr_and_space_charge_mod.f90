!+
! See the paper:
!   "Coherent Synchrotron Radiation Simulations for Off-Axis Beams Using the Bmad Toolkit"
!   D. Sagan & C. Mayes
!   Proceedings of IPAC2017, Copenhagen, Denmark THPAB076
!   https://accelconf.web.cern.ch/ipac2017/papers/thpab076.pdf
!-

module csr_and_space_charge_mod

use beam_utils
use bmad_interface
use spline_mod
use super_recipes_mod, only: super_zbrent
use open_spacecharge_mod
use csr3d_mod, only: csr3d_steady_state_solver
use bunch_soa_mod
use bunch_device_mod
use radiation_mod, only: radiation_map_setup

! csr_ele_info_struct holds info for a particular lattice element
! The centroid "chord" is the line from the centroid position at the element entrance to
! the centroid position at the element exit end.

type csr_ele_info_struct
  type (ele_struct), pointer :: ele            ! lattice element
  type (coord_struct) orbit0, orbit1           ! centroid orbit at entrance/exit ends
  type (floor_position_struct) floor0, floor1  ! Floor position of centroid at entrance/exit ends
  type (floor_position_struct) ref_floor0, ref_floor1  ! Floor position of element ref coords at entrance/exit ends
  type (spline_struct) spline                  ! Spline for centroid orbit. spline%x = distance along chord.
                                               !   The spline is zero at the ends by construction.
  real(rp) theta_chord                         ! Reference angle of chord in z-x plane
  real(rp) L_chord                             ! Chord Length. Negative if bunch moves backwards in element.
  real(rp) dL_s                                ! L_s(of element) - L_chord
end type

type csr_bunch_slice_struct  ! Structure for a single particle bin.
  real(rp) :: x0 = 0, y0 = 0 ! Transverse center of the particle distrubution
  real(rp) :: z0_edge = 0    ! Left (min z) edge of bin
  real(rp) :: z1_edge = 0    ! Right (max z) edge of bin
  real(rp) :: z_center = 0   ! z at center of bin.
  real(rp) :: sig_x = 0      ! particle's RMS width
  real(rp) :: sig_y = 0      ! particle's RMS width
  real(rp) :: charge = 0     ! charge of the particles
  real(rp) :: dcharge_density_dz = 0      ! Charge density gradient 
  real(rp) :: edge_dcharge_density_dz = 0 ! gradient between this and preceeding bin. [Evaluated at bin edge.]
  real(rp) :: kick_csr = 0                ! CSR kick
  real(rp) :: coef_lsc_plus(0:2,0:2) = 0  ! LSC Kick coefs.
  real(rp) :: coef_lsc_minus(0:2,0:2) = 0 ! LSC Kick coefs.
  real(rp) :: kick_lsc = 0
  real(rp) :: n_particle = 0 ! Number of particles in slice can be a fraction since particles span multiple bins.
end type

! csr_kick1_struct stores the CSR kick, kick integral etc. for a given source and kick positions.
! This structure also holds info on parameters that go into the kick calculation.
! Since an integration step involves one kick position and many source positions,
! the information that is only kick position dependent is held in the csr_struct and
! the csr_struct holds an array of csr_kick1_structs, one for each dz.

type csr_kick1_struct ! Sub-structure for csr calculation cache
  real(rp) I_csr            ! Kick integral.
  real(rp) I_int_csr        ! Integrated Kick integral.
  real(rp) image_kick_csr   ! kick.
  real(rp) L_vec(3)         ! L vector in global coordinates.
  real(rp) L                ! Distance between source and kick points.
  real(rp) dL               ! = epsilon_L = Ls - L
  real(rp) dz_particles     ! Kicked particle - source particle position at constant time.
  real(rp) s_chord_source   ! Source point coordinate along chord.
  real(rp) theta_L          ! Angle of L vector
  real(rp) theta_sl         ! Angle between velocity of particle at source pt and L
  real(rp) theta_lk         ! Angle between L and velocity of kicked particle
  integer ix_ele_source     ! Source element index.
  type (floor_position_struct) floor_s  ! Floor position of source pt
end type

type csr_particle_position_struct
  real(rp) :: r(3)       ! particle position
  real(rp) :: charge     ! particle charge
end type

! Per-particle quantities used by the CSR and space charge binning and kicks. Points either into
! bunch%particle(:) (strided, see csr_view_particles) or into a bunch_soa_struct (contiguous, see
! csr_view_soa) so the same routines serve both bunch layouts.

type csr_particle_view_struct
  real(rp), pointer :: x(:) => null(), px(:) => null(), y(:) => null(), py(:) => null()
  real(rp), pointer :: z(:) => null(), pz(:) => null()
  real(rp), pointer :: beta(:) => null(), p0c(:) => null(), charge(:) => null()
  integer, pointer :: state(:) => null(), species(:) => null()
end type

type csr_struct           ! Structurture for binning particle averages
  real(rp) gamma, gamma2        ! Relativistic gamma factor.
  real(rp) rel_mass             ! m_particle / m_electron
  real(rp) beta                 ! Relativistic beta factor.
  real(rp) :: dz_slice = 0      ! Bin width
  real(rp) ds_track_step        ! True step size
  real(rp) s_kick               ! Kick point longitudinal location (element ref coords) from entrance end
  real(rp) s_chord_kick         ! Kick point along beam centroid line
  real(rp) y_source             ! Height of source particle.
  real(rp) kick_factor          ! Coefficient to scale the kick
  real(rp) actual_track_step    ! ds_track_step scalled by Length_centroid_chord / Length_element ratio
  real(rp) x0_bunch, y0_bunch   ! Bunch centroid
  type(floor_position_struct) floor_k   ! Floor coords at kick point
  integer species                       ! Particle type
  integer ix_ele_kick                   ! Same as element being tracked through.
  type (csr_bunch_slice_struct), allocatable :: slice(:)    ! slice(i) refers to the i^th bunch slice.
  type (csr_kick1_struct), allocatable :: kick1(:)          ! kick1(i) referes to the kick between two slices i bins apart.
  type (csr_ele_info_struct), allocatable :: eleinfo(:)     ! Element-by-element information.
  type (ele_struct), pointer :: kick_ele                    ! Element where the kick pt is == ele tracked through.
  type (mesh3d_struct) :: mesh3d
  type (csr_particle_position_struct), allocatable :: position(:)
end type

! Used to pass state to the ddz_calc_csr callback without host association (which would force
! a stack trampoline and an executable stack). See s_source_calc.
type (csr_kick1_struct), pointer, private :: csr_kick1_ptr
type (csr_struct), pointer, private :: csr_csr_ptr
type (csr_ele_info_struct), pointer, private :: csr_einfo_s_ptr
real(rp), pointer, private :: csr_dr_match_ptr(:)
!$OMP THREADPRIVATE(csr_kick1_ptr, csr_csr_ptr, csr_einfo_s_ptr, csr_dr_match_ptr)

! Tables for evaluating, in ddz_calc_csr, the summed dspline_len of all elements between the
! source and kick elements without looping over them. See csr_dl_extend.
!   csr_dl_theta(i)    -- Chord angle of element i unwrapped modulo pi (neighbors differ by <= pi/2).
!   csr_dl_mom(:,i)    -- Moments summed from the start of i's block through i.
!   csr_dl_blk_min/max -- Min/max of csr_dl_theta over each block.
integer, parameter, private :: csr_dl_block = 32

! Bins per chunk of the parallel CSR source point search (see csr_bin_kicks).
integer, parameter, private :: csr_kick_chunk = 64
real(rp), allocatable, private :: csr_dl_theta(:), csr_dl_mom(:,:), csr_dl_blk_min(:), csr_dl_blk_max(:)
!$OMP THREADPRIVATE(csr_dl_theta, csr_dl_mom, csr_dl_blk_min, csr_dl_blk_max)

! Cache of csr%eleinfo between track1_bunch_csr calls. See csr_eleinfo_get.
! Entries 0 through csr_eleinfo_n are valid; -1 means the cache is empty.
! The cache is only used between csr_eleinfo_cache_begin and _end (called by track_bunch) in the same
! thread; csr_eleinfo_depth counts nested begin calls. Elsewhere the info is rebuilt for every call.
type (csr_ele_info_struct), allocatable, private :: csr_eleinfo_cache(:)
type (branch_struct), pointer, private :: csr_eleinfo_branch => null()
integer, private :: csr_eleinfo_n = -1
integer, private :: csr_eleinfo_depth = 0
!$OMP THREADPRIVATE(csr_eleinfo_cache, csr_eleinfo_branch, csr_eleinfo_n, csr_eleinfo_depth)

! Per-particle bin weights and first bin index used by csr_bin_view. Kept between calls since for large
! bunches allocating them every step (and faulting in fresh pages) is a noticeable cost.
real(rp), allocatable, target, private :: csr_bin_ovl(:,:)
integer, allocatable, target, private :: csr_bin_ix0(:)
!$OMP THREADPRIVATE(csr_bin_ovl, csr_bin_ix0)

! SoA bunch kept for the whole of a track1_bunch_csr call when the fast kernels are on.
! Reused between calls to avoid reallocating bunch sized arrays. Shared, so only used outside
! parallel regions.
type (bunch_soa_struct), target, private, save :: csr_soa

! State of csr_soa while it holds a bunch (track1_bunch_csr, track1_bunch_sliced).
type, private :: soa_session_struct
  logical :: use_dev = .false.        ! csr_soa is resident on the device (bunch_device_mod).
  logical :: stale = .false.          ! bunch%particle is behind csr_soa.
  real(rp) :: p0c_checked = -1        ! See fast_track1_soa.
end type
private soa_track_slice, soa_track_wake_slice, soa_sync_bunch, soa_dev_to_host, soa_host_changed
private soa_save_step, soa_save_due, soa_save_due_end, soa_sr_wake, soa_acquire, soa_leave

! A bunch held between tracking calls (bunch_hold_begin): csr_soa (and with a device backend the device
! copy) then stays the current copy of the bunch's particles from one element to the next, and
! bunch%particle is only written back by bunch_hold_release.
logical, private, save :: hold_on = .false.          ! Holding enabled.
logical, private, save :: hold_active = .false.      ! csr_soa holds the particles of the bunch identified below.
integer(8), private, save :: hold_id = 0
integer, private, save :: hold_n = 0
type (soa_session_struct), private, save :: hold_ss

! Scratch for the wake kicks of a device resident bunch (soa_sr_wake).
real(rp), allocatable, target, private, save :: wk_x(:), wk_y(:), wk_z(:), wk_px(:), wk_py(:), wk_pz(:), wk_p0c(:)
integer, allocatable, target, private, save :: wk_state(:), wk_state0(:)

contains

!----------------------------------------------------------------------------
!----------------------------------------------------------------------------
!----------------------------------------------------------------------------
!+
! Subroutine track1_bunch_csr (bunch, ele, centroid, err, s_start, s_end, bunch_track)
!
! Routine to track a bunch of particles through an element with csr radiation effects.
!
! Input:
!   bunch         -- Bunch_struct: Starting bunch position.
!   ele           -- Ele_struct: The element to track through. Must be part of a lattice.
!   centroid(0:)  -- coord_struct, Approximate beam centroid orbit for the lattice branch.
!                      Calculate this before beam tracking by tracking a single particle.
!   s_start       -- real(rp), optional: Starting position relative to ele. Default = 0
!   s_end         -- real(rp), optional: Ending position. Default is ele length.
!   bunch_track   -- bunch_track_struct, optional: Existing tracks. If bunch_track%n_pt = -1 then
!                        Overwrite any existing track.
!
! Output:
!   bunch       -- Bunch_struct: Ending bunch position.
!   err         -- Logical: Set true if there is an error. EG: Too many particles lost.
!   bunch_track -- bunch_track_struct, optional: track information if the tracking method does
!                        tracking step-by-step. When tracking through multiple elements, the 
!                        trajectory in an element is appended to the existing trajectory. 
!-

subroutine track1_bunch_csr (bunch, ele, centroid, err, s_start, s_end, bunch_track)

implicit none

type (bunch_struct), target :: bunch
type (coord_struct), pointer :: pt, c0
type (ele_struct), target :: ele
type (bunch_track_struct), optional :: bunch_track
type (branch_struct), pointer :: branch
type (ele_struct) :: runt
type (ele_struct), pointer :: ele0, s_ele
type (csr_struct), target :: csr
type (csr_ele_info_struct), pointer :: eleinfo
type (coord_struct), target :: centroid(0:)
type (floor_position_struct) floor
type (csr_particle_view_struct) v

real(rp), optional :: s_start, s_end
real(rp) s0_step, vec0(6), vec(6), theta_chord, theta0, theta1, L
real(rp) e_tot, f1, x, z, ds_step, s_save_last
type (soa_session_struct) ss

integer i, j, n, ie, ns, nb, n_step, n_live, i_step
integer :: iu_wake

character(*), parameter :: r_name = 'track1_bunch_csr'
logical err, err_flag, parallel0, parallel1, use_soa, tracked, overlap

! Init

err = .true.
csr%kick_ele => ele    ! Element where the kick pt is == ele tracked through.
branch => pointer_to_branch(ele)

if (ele%space_charge_method == fft_3d$) then
  c0 => centroid(ele%ix_ele)
  call convert_pc_to((1+c0%vec(6)) * c0%p0c, c0%species, gamma = csr%mesh3d%gamma)
  csr%mesh3d%nhi = space_charge_com%space_charge_mesh_size
endif

if (centroid(ele%ix_ele)%state /= alive$) then
  call out_io (s_error$, r_name, &
          'CENTROID REFERENCE PARTICLE FOR CSR SPACE CHARGE CALC HAS BEEN LOST AT ELEMENT: ' // ele_full_name(ele), &
          'THE CALCULATION CANNOT BE DONE.', &
          'ALL PARTICLES IN THE BUNCH WILL BE MARKED AS LOST.')
  call bunch_hold_release (bunch)
  bunch%particle%state = lost$
  return
endif

! No CSR for a zero length element.
! And taylor elements get ignored.

if (ele%value(l$) == 0 .or. ele%key == taylor$) then
  call track1_bunch_hold_hom (bunch, ele, tracked)
  if (.not. tracked) then
    call bunch_hold_release (bunch)
    call track1_bunch_hom (bunch, ele)
  endif
  err = .false.
  return
endif

! n_step is the number of steps to take when tracking through the element.
! csr%ds_step is the true step length.

if (ele%csr_method == one_dim$ .and. (ele%key == wiggler$ .or. ele%key == undulator$) .and. &
                                (ele%field_calc == planar_model$ .or. ele%field_calc == helical_model$)) then
  call out_io (s_warn$, r_name, 'CALCULATION OF CSR EFFECTS IN PLANAR OR HELICAL MODEL WIGGLERS MAY BE INVALID SINCE', &
                                'CSR TRACKING USES A SPLINE FIT FOR THE CENTROID ORBIT WHICH IS INACCURATE FOR A WIGGLING ORBIT.', &
                                'FOR: ' // ele%name)
endif

if (space_charge_com%n_bin <= space_charge_com%particle_bin_span + 1) then
  if (space_charge_com%n_bin == 0) then
    call out_io (s_error$, r_name, &
            'SPACE_CHARGE_COM%N_BIN IS ZERO WHICH INDICATES THAT THE SPACE_CHARGE_COM STRUCTURE HAS NOT BEEN SET BY THE USER.', &
            'ALL PARTICLES IN THE BUNCH WILL BE MARKED AS LOST.')
  else
    call out_io (s_error$, r_name, &
            'SPACE_CHARGE_COM%N_BIN (= \i0\) MUST BE GREATER THAN SPACE_CHARGE_COM%PARTICLE_BIN_SPAN+1 (= \i0\+1)!', &
            'ALL PARTICLES IN THE BUNCH WILL BE MARKED AS LOST.', &
             i_array = [space_charge_com%n_bin, space_charge_com%particle_bin_span])
  endif
  call bunch_hold_release (bunch)
  bunch%particle%state = lost$
  return
endif

! make sure that ele_len / track_step is an integer.

csr%ds_track_step = ele%value(csr_ds_step$)
if (csr%ds_track_step == 0) csr%ds_track_step = space_charge_com%ds_track_step
if (csr%ds_track_step == 0) then
  call out_io (s_fatal$, r_name, 'NEITHER SPACE_CHARGE_COM%DS_TRACK_STEP NOR CSR_TRACK_STEP FOR THIS ELEMENT ARE SET! ' // ele%name)
  if (global_com%exit_on_error) call err_exit
  return
endif

n_step = max (1, nint(ele%value(l$) / csr%ds_track_step))
csr%ds_track_step = ele%value(l$) / n_step

! Calculate beam centroid info at element edges, etc.
! This only depends on the lattice geometry and the centroid orbit so it is cached between calls.
! csr_eleinfo_put must be called before returning to give the info back to the cache.

n = min(ele%ix_ele+10, branch%n_ele_track)
call csr_eleinfo_get (csr, ele, branch, centroid, n, err_flag)
if (err_flag) return

!

csr%species = bunch%particle(1)%species
csr%ix_ele_kick = ele%ix_ele
csr%actual_track_step = csr%ds_track_step * (csr%eleinfo(ele%ix_ele)%L_chord / ele%value(l$))

! With the fast kernels on, the bunch is held as a SoA bunch for the whole element. Runts the kernels
! support are tracked in place, and bunch%particle is only brought up to date (sync_bunch) when needed:
! for runts tracked by track1_bunch_hom, for bunch_track saves, and on return.
! With a device backend the SoA bunch lives on the device across the steps; the host copy is brought
! up to date (dev_to_host) only where the CPU reads it, and the device told (host_changed) where the
! CPU writes it.

use_soa = csr_use_soa(ele, branch%param)
if (use_soa) then
  if (ele%space_charge_method /= fft_3d$) csr%mesh3d%nhi = space_charge_com%space_charge_mesh_size
  if (bunch_held(bunch)) then
    call soa_acquire (ss, bunch, csr%mesh3d, branch%param%particle)
    if (present(s_start)) then
      if (soa_save_due(bunch_track, s_start + ele%s_start)) call save_soa_step (s_start)
    else
      if (soa_save_due_end(ss, bunch_track, ele%s_start)) call soa_save_step (ss, bunch, ele, bunch_track)
    endif
  else
    call save_a_bunch_step (ele, bunch, bunch_track, s_start)
    call soa_acquire (ss, bunch, csr%mesh3d, branch%param%particle)
  endif
  call csr_view_soa (csr_soa, v)
else
  call bunch_hold_release (bunch)
  call save_a_bunch_step (ele, bunch, bunch_track, s_start)
  ss = soa_session_struct()
  call csr_view_particles (bunch%particle, v)
endif

!----------------------------------------------------------------------------------------
! Loop over the tracking steps
! runt is the element that is tracked through at each step.

do i_step = 0, n_step

  ! track through the runt

  if (i_step /= 0) then
    call element_slice_iterator (ele, branch%param, i_step, n_step, runt, s_start, s_end)
    if (use_soa) then
      if (.not. bunch_wake_here(runt)) then
        call soa_track_slice (ss, bunch, runt, branch%param, tracked)
      else
        call soa_track_wake_slice (ss, bunch, runt, branch%param, tracked)
      endif
      if (.not. tracked) then
        call sync_bunch()
        call track1_bunch_hom (bunch, runt)
        call bunch_to_soa (bunch, csr_soa)
        call csr_view_soa (csr_soa, v)
        call host_changed()
        ss%p0c_checked = -1
      endif
    else
      call track1_bunch_hom (bunch, runt)
    endif
  endif

  s0_step = i_step * csr%ds_track_step
  if (present(s_start)) s0_step = s0_step + s_start

  ! Cannot do a realistic calculation if there are less particles than bins

  ! With a resident device bunch the live count comes back with the bin sums (csr_bin_view checks it).

  if (.not. ss%use_dev) then
    n_live = count(v%state == alive$)
    if (n_live < space_charge_com%n_bin) then
      call out_io (s_error$, r_name, 'NUMBER OF LIVE PARTICLES: \i0\ ', &
                            'LESS THAN NUMBER OF BINS FOR CSR CALC.', &
                            'AT ELEMENT: ' // trim(ele%name) // '  [# \i0\] ', &
                            i_array = [n_live, ele%ix_ele ])
      call finish()
      return
    endif
  endif

  ! Assume a linear energy gain in a cavity

  f1 = s0_step / ele%value(l$)
  e_tot = (1 - f1) * branch%ele(ele%ix_ele-1)%value(e_tot$) + f1 * ele%value(e_tot$)
  call convert_total_energy_to (e_tot, branch%param%particle, csr%gamma, beta = csr%beta)
  csr%gamma2 = csr%gamma**2
  csr%rel_mass = mass_of(branch%param%particle) / m_electron 

  ! On the device, a CSR-only step overlaps the host's source point search (csr_bin_kicks phase 1) with the
  ! binning on the device (csr_bin_view phase 1 starts it, phase 2 collects it). Same results.

  overlap = (ss%use_dev .and. ele%csr_method == one_dim$ .and. ele%space_charge_method /= slice$ .and. &
             space_charge_com%n_shield_images == 0)
  if (ele%space_charge_method == slice$ .or. (ele%csr_method == one_dim$ .and. .not. ss%use_dev)) call dev_to_host()
  if (overlap) then
    call csr_bin_view (ele, v, csr, err_flag, phase = 1)
  else
    call csr_bin_view (ele, v, csr, err_flag)
  endif
  ss%stale = (ss%stale .or. (use_soa .and. err_flag))
  if (err_flag) then
    call finish()
    return
  endif

  csr%s_kick = s0_step
  csr%s_chord_kick = s_ref_to_s_chord (s0_step, csr%eleinfo(ele%ix_ele))
  z = csr%s_chord_kick
  x = spline1(csr%eleinfo(ele%ix_ele)%spline, z)
  theta_chord = csr%eleinfo(ele%ix_ele)%theta_chord
  csr%floor_k%r = [x*cos(theta_chord)+z*sin(theta_chord), 0.0_rp, -x*sin(theta_chord)+z*cos(theta_chord)] + &
                      csr%eleinfo(ele%ix_ele)%floor0%r
  csr%floor_k%theta = theta_chord + spline1(csr%eleinfo(ele%ix_ele)%spline, z, 1)

  ! ns = 0 is the unshielded kick.

  if (overlap) then
    csr%kick_factor = 1
    if (i_step == 0 .or. i_step == n_step) csr%kick_factor = csr%kick_factor / 2
    csr%y_source = 0
    call csr_bin_kicks (ele, s0_step, csr, err_flag, phase = 1)
    if (.not. err_flag) call csr_bin_view (ele, v, csr, err_flag, phase = 2)
    if (.not. err_flag) call csr_bin_kicks (ele, s0_step, csr, err_flag, phase = 2)
    if (err_flag) then
      ss%stale = .true.
      call finish()
      return
    endif

  elseif (ele%space_charge_method == slice$ .or. ele%csr_method == one_dim$) then
    do ns = 0, space_charge_com%n_shield_images
      ! The factor of -1^ns accounts for the sign of the image currents
      ! Take into account that at the endpoints we are only putting in a half kick.
      ! The factor of two is due to there being image currents both above and below.

      csr%kick_factor = (-1)**ns
      if (i_step == 0 .or. i_step == n_step) csr%kick_factor = csr%kick_factor / 2
      if (ns /= 0) csr%kick_factor = 2 * csr%kick_factor

      csr%y_source = ns * space_charge_com%beam_chamber_height

      call csr_bin_kicks (ele, s0_step, csr, err_flag)
      if (err_flag) then
        call finish()
        return
      endif
    enddo
  endif

  ! Give particles a kick. The CSR and slice space charge kicks run on the host; the 3D space charge
  ! kick runs on the device while the bunch is resident (apply_fft_3d_kicks).

  if (ele%space_charge_method == slice$ .or. (ele%csr_method == one_dim$ .and. .not. ss%use_dev)) call dev_to_host()
  call csr_and_sc_apply_kicks_view (ele, csr, v)
  if (ele%space_charge_method == slice$ .or. (ele%csr_method == one_dim$ .and. .not. ss%use_dev)) call host_changed()

  if (use_soa) then
    if (fast_track_fp32_proxy .and. .not. ss%use_dev) call soa_round_fp32 (csr_soa)
    ss%stale = .true.
    if (bunch_track_save_due(s0_step)) call save_soa_step(s0_step)
  else
    call save_a_bunch_step (ele, bunch, bunch_track, s0_step)
  endif

  ! Record wake to file?

  if (space_charge_com%diagnostic_output_file /= '') then
    iu_wake = lunget()
    open (iu_wake, file = space_charge_com%diagnostic_output_file, access = 'append')
    if (i_step == 0) then
      write (iu_wake, '(a)') '!------------------------------------------------------------'
      write (iu_wake, '(a, i6, 2x, a)') '! ', ele%ix_ele, trim(ele%name)
    endif
    write (iu_wake, '(a)') '!#-----------------------------'
    write (iu_wake, '(a, i4, f12.6)') '! Step index:', i_step
    write (iu_wake, '(a, f12.6)') '! S-position:', s0_step
    write (iu_wake, '(a)') '!         Z   Charge/Meter    CSR_Kick/m       I_CSR/m      S_Source' 
    if (allocated(csr%kick1)) then
      ds_step = csr%kick_factor * csr%actual_track_step
      do j = 1, space_charge_com%n_bin
        ele0 => branch%ele(csr%kick1(j)%ix_ele_source)
        write (iu_wake, '(f14.10, 4es14.6)') csr%slice(j)%z_center, &
                    csr%slice(j)%charge/csr%dz_slice, csr%slice(j)%kick_csr/ds_step, &
                    csr%kick1(j)%I_csr/ds_step, ele0%s_start + csr%kick1(j)%s_chord_source
      enddo
    elseif (i_step == 0) then
      write (iu_wake, '(a)') 'Note: CSR wake not calculated for element: ' // ele%name
      write (iu_wake, '(a)') '      Check settings of ele%space_charge_method and ele%csr_method.'
    endif
    close (iu_wake)
  endif

enddo

call finish()
err = .false.

!------------------------------------------------------------------------
contains

subroutine sync_bunch()
call soa_sync_bunch (ss, bunch)
end subroutine sync_bunch

subroutine finish()
if (use_soa) then
  call soa_leave (ss, bunch, bunch_track)
else
  call sync_bunch()
endif
call csr_eleinfo_put (csr)
end subroutine finish

subroutine dev_to_host()
call soa_dev_to_host (ss)
end subroutine dev_to_host

subroutine host_changed()
call soa_host_changed (ss)
end subroutine host_changed

subroutine save_soa_step (s_body)
real(rp) s_body
call soa_save_step (ss, bunch, ele, bunch_track, s_body)
end subroutine save_soa_step

! Mirrors the test in save_a_bunch_step: True if a call with s_body would save a track point.

function bunch_track_save_due (s_body) result (is_due)
real(rp) s_body
logical is_due
is_due = soa_save_due(bunch_track, s_body + ele%s_start)
end function bunch_track_save_due


end subroutine track1_bunch_csr

!----------------------------------------------------------------------------
!----------------------------------------------------------------------------
!----------------------------------------------------------------------------
!+
! Subroutine track1_bunch_sliced (bunch, ele, n_slice, err, bunch_track)
!
! Routine to track a bunch through ele in n_slice slices, with bunch_track saves, as tao_beam_track does
! for an element without CSR and space charge: for each slice from element_slice_iterator, track1_bunch
! through the slice and then save_a_bunch_step. With the fast kernels (see fast_track_enabled) the bunch is
! held as a SoA bunch, and with a device backend kept on the device, for the whole element; the saves are
! computed from it. The tracking and the saves are the same as for the slice by slice calls.
! Only for an element and bunch for which track1_bunch_sliced_ok is True.
!
! Input:
!   bunch         -- bunch_struct: Starting bunch.
!   ele           -- ele_struct: Element to track through. Its CSR and space charge must be off.
!   n_slice       -- integer: Number of slices.
!   bunch_track   -- bunch_track_struct, optional: Existing track (see save_a_bunch_step).
!
! Output:
!   bunch         -- bunch_struct: Ending bunch.
!   err           -- logical: Set True if there is an error.
!   bunch_track   -- bunch_track_struct, optional: Track with the saves appended.
!-

subroutine track1_bunch_sliced (bunch, ele, n_slice, err, bunch_track)

!$ use omp_lib, only: omp_in_parallel
implicit none

type (bunch_struct), target :: bunch
type (ele_struct), target :: ele
type (bunch_track_struct), optional :: bunch_track
type (ele_struct) slice
type (branch_struct), pointer :: branch
type (soa_session_struct) ss
type (mesh3d_struct) mesh3d

integer n_slice, i, j
logical err, tracked

!

err = .false.
branch => pointer_to_branch(ele)

mesh3d%nhi = space_charge_com%space_charge_mesh_size
call soa_acquire (ss, bunch, mesh3d, branch%param%particle)

do i = 1, n_slice
  call element_slice_iterator (ele, branch%param, i, n_slice, slice)

  ! track1_bunch_hom: save at the slice start, track (wakes: save also at the slice end).
  if (soa_save_due(bunch_track, 0.0_rp + slice%s_start)) call soa_save_step (ss, bunch, slice, bunch_track, 0.0_rp)
  if (bunch_wake_here(slice)) then
    call soa_track_wake_slice (ss, bunch, slice, branch%param, tracked)
    if (soa_save_due(bunch_track, slice%value(l$) + slice%s_start)) &
                                  call soa_save_step (ss, bunch, slice, bunch_track, slice%value(l$))
  else
    call soa_track_slice (ss, bunch, slice, branch%param, tracked)
  endif
  if (.not. tracked) then
    call out_io (s_fatal$, 'track1_bunch_sliced', 'SLICE NOT TRACKED: ' // ele%name)
    if (global_com%exit_on_error) call err_exit
    err = .true.
    exit
  endif

  ! save_a_bunch_step without s_body, as tao_beam_track calls it after the slice.
  if (soa_save_due_end(ss, bunch_track, slice%s)) call soa_save_step (ss, bunch, slice, bunch_track)
enddo

call soa_leave (ss, bunch, bunch_track)
bunch%ix_ele = slice%ix_ele
if (slice%value(l$) /= 0) bunch%t0 = real_garbage$
call deallocate_ele_pointers (slice)

end subroutine track1_bunch_sliced

!----------------------------------------------------------------------------
!----------------------------------------------------------------------------
!----------------------------------------------------------------------------
!+
! Function track1_bunch_sliced_ok (bunch, ele) result (ok)
!
! True if track1_bunch_sliced can track bunch through ele: the fast kernels support ele, and there are no
! track1 or wake hooks, long range wakes, radiation, CSR or space charge, and bunch is in s coordinates.
!
! Input:
!   bunch     -- bunch_struct: Bunch to track.
!   ele       -- ele_struct: Element to track through.
!
! Output:
!   ok        -- logical: True if track1_bunch_sliced may be used.
!-

function track1_bunch_sliced_ok (bunch, ele) result (ok)

implicit none

type (bunch_struct) bunch
type (ele_struct), target :: ele
type (ele_struct), pointer :: wake_ele
type (branch_struct), pointer :: branch
real(rp) ds_wake
logical ok

!

branch => pointer_to_branch(ele)
ok = (csr_use_soa(ele, branch%param) .and. ele%tracking_method /= taylor$ .and. ele%key /= match$ .and. &
      .not. associated(track1_bunch_hook_ptr) .and. .not. associated(track1_wake_hook_ptr) .and. &
      .not. bunch%drift_between_t_and_s .and. .not. bmad_com%radiation_damping_on .and. &
      .not. bmad_com%radiation_fluctuations_on .and. &
      .not. (bmad_com%csr_and_space_charge_on .and. (ele%csr_method /= off$ .or. ele%space_charge_method /= off$)))
if (.not. ok) return
wake_ele => pointer_to_wake_ele(ele, ds_wake)
if (associated(wake_ele)) ok = (size(wake_ele%wake%lr%mode) == 0)

end function track1_bunch_sliced_ok

!----------------------------------------------------------------------------
!----------------------------------------------------------------------------
!----------------------------------------------------------------------------
!+
! Subroutine bunch_hold_begin ()
!
! Routine to start holding bunches between tracking calls: after track1_bunch_csr, track1_bunch_sliced or
! track1_bunch_hold_hom the particles stay in the SoA bunch (on the device with a device backend) and
! bunch%particle is out of date until bunch_hold_release. Only one bunch is held at a time. While a bunch
! is held, only these routines, track1_bunch, bunch_hold_params and bunch_hold_n_dead may be given it;
! anything else must call bunch_hold_release first.
!-

subroutine bunch_hold_begin ()
hold_on = .true.
end subroutine bunch_hold_begin

!----------------------------------------------------------------------------
!+
! Subroutine bunch_hold_end (bunch)
!
! Routine to write the held bunch back (bunch_hold_release) and stop holding.
!-

subroutine bunch_hold_end (bunch)
type (bunch_struct) bunch
call bunch_hold_release (bunch)
hold_on = .false.
end subroutine bunch_hold_end

!----------------------------------------------------------------------------
!+
! Function bunch_held (bunch) result (held)
!
! True if the particles of bunch are held (see bunch_hold_begin): bunch%particle is out of date.
!-

function bunch_held (bunch) result (held)
type (bunch_struct) bunch
logical held
held = hold_active
if (.not. held) return
held = allocated(bunch%particle)
if (held) held = (loc(bunch%particle) == hold_id .and. size(bunch%particle) == hold_n)
end function bunch_held

!----------------------------------------------------------------------------
!+
! Subroutine bunch_hold_release (bunch)
!
! Routine to bring bunch%particle up to date if bunch is held, and to stop holding it.
!-

subroutine bunch_hold_release (bunch)
type (bunch_struct) bunch
if (.not. hold_active) return
if (.not. bunch_held(bunch)) then
  call out_io (s_fatal$, 'bunch_hold_release', 'A DIFFERENT BUNCH IS HELD.')
  if (global_com%exit_on_error) call err_exit
  return
endif
hold_active = .false.
if (hold_ss%use_dev) call bunch_device_resident_end (csr_soa)
call soa_sync_bunch (hold_ss, bunch)
end subroutine bunch_hold_release

!----------------------------------------------------------------------------
!+
! Subroutine bunch_hold_params (bunch, bunch_params, error, print_err)
!
! calc_bunch_params for a bunch that may be held: computed from the held SoA bunch (with a device backend,
! from device moments, error then False) without writing bunch%particle.
!-

subroutine bunch_hold_params (bunch, bunch_params, error, print_err)
type (bunch_struct) bunch
type (bunch_params_struct) bunch_params
logical error, done
logical, optional :: print_err

if (.not. bunch_held(bunch)) then
  call calc_bunch_params (bunch, bunch_params, error, print_err)
  return
endif
if (hold_ss%use_dev) then
  call bunch_device_bunch_params (csr_soa, bunch, bunch_params, done)
  if (done) then
    error = .false.
    return
  endif
  call bunch_device_sync_host (csr_soa)
endif
call calc_bunch_params_soa (csr_soa, bunch, bunch_params, error, print_err = print_err)
end subroutine bunch_hold_params

!----------------------------------------------------------------------------
!+
! Function bunch_hold_n_dead (bunch) result (n_dead)
!
! The number of particles neither alive nor pre_born, for a bunch that may be held.
!-

function bunch_hold_n_dead (bunch) result (n_dead)
type (bunch_struct) bunch
integer n_dead, n_live, n

if (.not. bunch_held(bunch)) then
  n_dead = count(bunch%particle%state /= alive$ .and. bunch%particle%state /= pre_born$)
  return
endif
n = csr_soa%n
if (hold_ss%use_dev) then
  ! The device leaves pre_born particles alone, so the host copy's count of them is current.
  n_live = bunch_device_n_live(csr_soa)
  n_dead = n - n_live - count(csr_soa%state(1:n) == pre_born$)
  return
endif
n_dead = count(csr_soa%state(1:n) /= alive$ .and. csr_soa%state(1:n) /= pre_born$)
end function bunch_hold_n_dead

!----------------------------------------------------------------------------
!+
! Subroutine track1_bunch_hold_hom (bunch, ele, done, bunch_track)
!
! track1_bunch_hom (direction 1) for a held bunch, on the SoA bunch. Not done (bunch untouched): the bunch
! is not held, or ele needs what only track1_bunch_hom does (wake hook, long range wakes, taylor tracking,
! radiation).
!-

subroutine track1_bunch_hold_hom (bunch, ele, done, bunch_track)
type (bunch_struct), target :: bunch
type (ele_struct), target :: ele
type (bunch_track_struct), optional :: bunch_track
type (ele_struct), pointer :: wake_ele
type (branch_struct), pointer :: branch
type (soa_session_struct) ss
type (mesh3d_struct) mesh3d
real(rp) ds_wake
logical done, tracked

done = .false.
if (.not. bunch_held(bunch)) return
if (associated(track1_wake_hook_ptr) .or. ele%tracking_method == taylor$ .or. &
    bmad_com%radiation_damping_on .or. bmad_com%radiation_fluctuations_on) return
wake_ele => pointer_to_wake_ele(ele, ds_wake)
if (associated(wake_ele)) then
  if (bmad_com%lr_wakes_on .and. size(wake_ele%wake%lr%mode) /= 0) return
endif

branch => pointer_to_branch(ele)
mesh3d%nhi = space_charge_com%space_charge_mesh_size
call soa_acquire (ss, bunch, mesh3d, branch%param%particle)
if (soa_save_due(bunch_track, 0.0_rp + ele%s_start)) call soa_save_step (ss, bunch, ele, bunch_track, 0.0_rp)
if (bunch_wake_here(ele)) then
  call soa_track_wake_slice (ss, bunch, ele, branch%param, tracked)
  if (ele%value(l$) /= 0) then
    if (soa_save_due(bunch_track, ele%value(l$) + ele%s_start)) &
                                    call soa_save_step (ss, bunch, ele, bunch_track, ele%value(l$))
  endif
else
  call soa_track_slice (ss, bunch, ele, branch%param, tracked)
endif
call soa_leave (ss, bunch, bunch_track)
done = .true.
end subroutine track1_bunch_hold_hom

!----------------------------------------------------------------------------
!----------------------------------------------------------------------------
!----------------------------------------------------------------------------
! Start a session on csr_soa for bunch: continue the held one, else convert bunch and bind it to the device.

subroutine soa_acquire (ss, bunch, mesh3d, particle)
type (soa_session_struct) ss
type (bunch_struct) bunch
type (mesh3d_struct) mesh3d
integer particle, j

if (bunch_held(bunch)) then
  ss = hold_ss
  ss%p0c_checked = -1
  hold_active = .false.
  if (ss%use_dev) call bunch_device_resident_check (csr_soa, mesh3d, ss%use_dev)
  return
endif
call bunch_hold_release (bunch)   ! A different bunch held: error.

!$OMP parallel do if (size(bunch%particle) > 10000)
do j = 1, size(bunch%particle)
  bunch%particle(j)%direction = 1   ! As track1_bunch_hom does.
enddo
!$OMP end parallel do
call bunch_to_soa (bunch, csr_soa)
ss = soa_session_struct()
call bunch_device_resident_begin (csr_soa, mesh3d, particle, ss%use_dev)
end subroutine soa_acquire

! End a session: hold the bunch if holding is on, else write it back.

subroutine soa_leave (ss, bunch, bunch_track)
type (soa_session_struct) ss
type (bunch_struct) bunch
type (bunch_track_struct), optional :: bunch_track

if (ss%use_dev .and. present(bunch_track)) call bunch_device_saves_finalize (bunch, bunch_track)
if (hold_on) then
  hold_active = .true.
  hold_id = loc(bunch%particle);  hold_n = size(bunch%particle)
  hold_ss = ss
  return
endif
if (ss%use_dev) call bunch_device_resident_end (csr_soa)
call soa_sync_bunch (ss, bunch)
end subroutine soa_leave

!----------------------------------------------------------------------------
!----------------------------------------------------------------------------
!----------------------------------------------------------------------------
! The routines below act on csr_soa holding bunch, with session state ss.

! Track csr_soa through slice r without wakes: device, else the CPU kernels, else track1 one particle at a
! time in place (as track1_bunch_hom would). Not tracked: a taylor slice the kernels do not support.

subroutine soa_track_slice (ss, bunch, r, param, tracked)
type (soa_session_struct) ss
type (bunch_struct) bunch
type (ele_struct) r
type (lat_param_struct) param
logical tracked, rad_err

tracked = .false.
if (ss%use_dev) call bunch_device_track_slice (csr_soa, r, param, tracked)
if (.not. tracked) then
  call soa_dev_to_host(ss)
  call fast_track1_soa (csr_soa, r, param, tracked, p0c_checked = ss%p0c_checked)
  if (tracked) call soa_host_changed(ss)
endif
if (.not. tracked .and. r%tracking_method /= taylor$) then
  call soa_dev_to_host(ss)
  if (bmad_com%radiation_damping_on .or. bmad_com%radiation_fluctuations_on) call radiation_map_setup(r, rad_err)
  call fast_track1_soa_fallback (csr_soa, bunch, r, param, &
                   r%tracking_method /= symp_lie_ptc$ .and. global_com%mp_threading_is_safe)
  call soa_host_changed(ss)
  ss%p0c_checked = -1
  tracked = .true.
endif
if (tracked) ss%stale = .true.
end subroutine soa_track_slice

! track1_bunch_hom for a slice r with wakes, on csr_soa: the slice up to the wake point, the short range
! wake kicks on the SoA arrays, then the rest of the slice. Not tracked (bunch untouched): long range
! wakes, a wake hook, or a taylor slice.

subroutine soa_track_wake_slice (ss, bunch, r, param, tracked)
type (soa_session_struct) ss
type (bunch_struct) bunch
type (ele_struct) r
type (lat_param_struct) param
type (ele_struct) half
type (ele_struct), pointer :: wake_ele
real(rp) ds_wake
integer n
logical tracked, err

tracked = .false.
wake_ele => pointer_to_wake_ele(r, ds_wake)
if (.not. associated(wake_ele) .or. associated(track1_wake_hook_ptr) .or. r%tracking_method == taylor$) return
if (bmad_com%lr_wakes_on .and. size(wake_ele%wake%lr%mode) /= 0) return

if (r%value(l$) == 0) then
  call soa_track_slice (ss, bunch, r, param, tracked)
else
  call transfer_ele (r, half, .true.)
  call create_element_slice (half, r, ds_wake, 0.0_rp, param, .true., .false., err)
  if (err) then
    call deallocate_ele_pointers (half)
    return
  endif
  call soa_track_slice (ss, bunch, half, param, tracked)
endif

if (r%value(l$) == 0) then
  call soa_sr_wake (ss, bunch, wake_ele, r%value(p0c$))
else
  call soa_sr_wake (ss, bunch, wake_ele, half%value(p0c$))
endif
ss%stale = .true.

if (r%value(l$) /= 0) then
  call create_element_slice (half, r, r%value(l$)-ds_wake, ds_wake, param, .false., .true., err, half)
  if (err .and. global_com%exit_on_error) call err_exit
  if (.not. err) call soa_track_slice (ss, bunch, half, param, tracked)
  call deallocate_ele_pointers (half)
endif
tracked = .true.
end subroutine soa_track_wake_slice

! Short range wake kicks of wake_ele on csr_soa. With the bunch on the device: from the device copy of x, y
! and z, with only the momentum kicks sent back. p0c_now is the reference momentum of the live particles
! (the exit p0c of the slice just tracked), which the device copy does not give exactly.

subroutine soa_sr_wake (ss, bunch, wake_ele, p0c_now)
type (soa_session_struct) ss
type (bunch_struct) bunch
type (ele_struct) wake_ele
real(rp) p0c_now
real(rp) z_lo, z_hi
real(rp), pointer :: zp(:)
integer, pointer :: sp(:)
integer n, mask, n_live
logical ok, modes

n = csr_soa%n
if (sr_wake_null(wake_ele)) then
  ! No kicks (see track1_bunch_hom); only the bunch length check.
  if (ss%use_dev) then
    call bunch_device_z_range (csr_soa, z_lo, z_hi, n_live, ok)
    if (ok) then
      if (n_live == 0 .or. wake_ele%wake%sr%z_max <= 0 .or. z_hi - z_lo <= wake_ele%wake%sr%z_max) return
    endif
  endif
  call soa_dev_to_host(ss)
  zp => csr_soa%z(1:n);  sp => csr_soa%state(1:n)
  call sr_wake_length_check (wake_ele, zp, sp)
  call soa_host_changed(ss)
  return
endif

! The z order is only used by the mode wakes (see track1_bunch_hom).
modes = (size(wake_ele%wake%sr%long) /= 0 .or. size(wake_ele%wake%sr%trans) /= 0)
call re_allocate (bunch%ix_z, n)
ok = .false.
if (ss%use_dev) then
  if (allocated(wk_z)) then
    if (size(wk_z) < n) deallocate (wk_x, wk_y, wk_z, wk_px, wk_py, wk_pz, wk_p0c, wk_state, wk_state0)
  endif
  if (.not. allocated(wk_z)) allocate (wk_x(n), wk_y(n), wk_z(n), wk_px(n), wk_py(n), wk_pz(n), wk_p0c(n), &
                                       wk_state(n), wk_state0(n))
  call bunch_device_get_coords (csr_soa, wk_x(1:n), wk_y(1:n), wk_z(1:n), wk_state(1:n), ok)
endif

if (ok) then
  wk_px(1:n) = 0;  wk_py(1:n) = 0;  wk_pz(1:n) = 0;  wk_p0c(1:n) = p0c_now
  wk_state0(1:n) = wk_state(1:n)
  if (modes) call order_in_z (wk_z(1:n), wk_state(1:n), bunch%ix_z, bunch%n_live)
  call track1_sr_wake_arr (wake_ele, bunch%ix_z, bunch%n_live, wk_x(1:n), wk_px(1:n), wk_y(1:n), &
                   wk_py(1:n), wk_z(1:n), wk_pz(1:n), csr_soa%charge(1:n), wk_p0c(1:n), wk_state(1:n))
  if (all(wk_state(1:n) == wk_state0(1:n))) then
    mask = 4
    if (size(wake_ele%wake%sr%trans) /= 0) mask = 7
    call bunch_device_add_kicks (csr_soa, wk_px(1:n), wk_py(1:n), wk_pz(1:n), mask)
  else
    ! Particles lost (bunch too long for the wake): kicks and states on the host copy.
    call soa_dev_to_host(ss)
    csr_soa%px(1:n) = csr_soa%px(1:n) + wk_px(1:n)
    csr_soa%py(1:n) = csr_soa%py(1:n) + wk_py(1:n)
    csr_soa%pz(1:n) = csr_soa%pz(1:n) + wk_pz(1:n)
    where (wk_state(1:n) /= wk_state0(1:n)) csr_soa%state(1:n) = wk_state(1:n)
    call soa_host_changed(ss)
  endif
  return
endif

call soa_dev_to_host(ss)
if (modes) call order_in_z (csr_soa%z(1:n), csr_soa%state(1:n), bunch%ix_z, bunch%n_live)
call track1_sr_wake_arr (wake_ele, bunch%ix_z, bunch%n_live, csr_soa%x(1:n), csr_soa%px(1:n), csr_soa%y(1:n), &
                 csr_soa%py(1:n), csr_soa%z(1:n), csr_soa%pz(1:n), csr_soa%charge(1:n), csr_soa%p0c(1:n), &
                 csr_soa%state(1:n))
call soa_host_changed(ss)
end subroutine soa_sr_wake

! Write csr_soa back to bunch%particle if it has changed since the last write.

subroutine soa_sync_bunch (ss, bunch)
type (soa_session_struct) ss
type (bunch_struct) bunch
if (.not. ss%stale) return
call soa_dev_to_host(ss)
call soa_to_bunch (csr_soa, bunch)
bunch%charge_live = bunch_charge_live(bunch)
ss%stale = .false.
end subroutine soa_sync_bunch

subroutine soa_dev_to_host (ss)
type (soa_session_struct) ss
if (ss%use_dev) call bunch_device_sync_host (csr_soa)
end subroutine soa_dev_to_host

subroutine soa_host_changed (ss)
type (soa_session_struct) ss
if (ss%use_dev) call bunch_device_host_changed ()
end subroutine soa_host_changed

! save_a_bunch_step (ele, bunch, bunch_track, s_body) for a save that is due (soa_save_due, soa_save_due_end),
! with the bunch parameters computed from csr_soa so that bunch%particle need not be brought up to date.

subroutine soa_save_step (ss, bunch, ele, bunch_track, s_body)
type (soa_session_struct) ss
type (bunch_struct) bunch
type (ele_struct) ele
type (bunch_track_struct) bunch_track
real(rp), optional :: s_body
integer n_pt
logical error, done

if (bmad_com%spin_tracking_on .or. csr_soa%has_spin .or. csr_soa%species(1) == photon$) then  ! Not handled by calc_bunch_params_soa.
  call soa_sync_bunch (ss, bunch)
  call save_a_bunch_step (ele, bunch, bunch_track, s_body)
  return
endif

if (.not. allocated (bunch_track%pt)) then
  allocate(bunch_track%pt(0:100))
  bunch_track%n_pt = -1
endif
if (bunch_track%n_pt < 0) bunch_track%n_pt = -1

call bunch_track_add_pt (bunch_track, n_pt)
call bunch_device_save_enqueue (csr_soa, bunch, n_pt, bunch_track%pt(n_pt)%s, done)
if (done) return
call soa_dev_to_host(ss)
call calc_bunch_params_soa (csr_soa, bunch, bunch_track%pt(n_pt), error, ele)
end subroutine soa_save_step

! The test of save_a_bunch_step with s_body: True if a save at s_here = s_body + ele%s_start is due.

function soa_save_due (bunch_track, s_here) result (is_due)
type (bunch_track_struct), optional :: bunch_track
real(rp) s_here
logical is_due
is_due = .false.
if (.not. present(bunch_track)) return
if (bunch_track%ds_save < 0) return
is_due = .true.
if (.not. allocated(bunch_track%pt)) return
if (bunch_track%n_pt < 0) return
is_due = (s_here >= bunch_track%pt(bunch_track%n_pt)%s + bunch_track%ds_save)
end function soa_save_due

! The test of save_a_bunch_step without s_body (on the mean s of the live particles), for csr_soa. On the
! device, where s is not kept per particle, s_dev (the position of the bunch) is used.

function soa_save_due_end (ss, bunch_track, s_dev) result (is_due)
type (soa_session_struct) ss
type (bunch_track_struct), optional :: bunch_track
real(rp) s_dev, s_last, s_due, s_lo, s_hi, s_err, s_here
integer i, n
logical is_due, not_finite

is_due = .false.
if (.not. present(bunch_track)) return
if (bunch_track%ds_save < 0) return
s_last = -1e30   ! As save_a_bunch_step.
if (allocated(bunch_track%pt)) then
  if (bunch_track%n_pt >= 0) s_last = bunch_track%pt(bunch_track%n_pt)%s
endif
s_due = s_last + bunch_track%ds_save

if (ss%use_dev) then
  is_due = (s_dev >= s_due)
  return
endif

n = 0;  s_lo = huge(1.0_rp);  s_hi = -huge(1.0_rp);  not_finite = .false.
!$OMP parallel do reduction(+:n) reduction(min:s_lo) reduction(max:s_hi) reduction(.or.:not_finite) &
!$OMP if (csr_soa%n > 10000)
do i = 1, csr_soa%n
  if (csr_soa%state(i) /= alive$) cycle
  n = n + 1
  s_lo = min(s_lo, csr_soa%s(i))
  s_hi = max(s_hi, csr_soa%s(i))
  if (.not. (abs(csr_soa%s(i)) <= huge(1.0_rp))) not_finite = .true.
enddo
!$OMP end parallel do
if (n == 0) return

s_err = 2 * n * epsilon(1.0_rp) * max(abs(s_lo), abs(s_hi))
if (not_finite .or. (s_hi + s_err >= s_due .and. s_lo - s_err < s_due)) then
  s_here = sum(csr_soa%s(1:csr_soa%n), csr_soa%state(1:csr_soa%n)==alive$)/n
  is_due = (s_here >= s_due)
else
  is_due = (s_hi + s_err >= s_due)
endif
end function soa_save_due_end

!----------------------------------------------------------------------------
!----------------------------------------------------------------------------
!----------------------------------------------------------------------------
!+
! Function csr_use_soa (ele, param) result (use_soa)
!
! Routine to decide if track1_bunch_csr keeps the bunch as a SoA bunch (bunch_soa_mod) while
! tracking through ele. Requires the fast kernels to be enabled (see fast_track_enabled), ele to be of
! a type the kernels support (for a bend: its interior slices), and not being inside a parallel
! region (the SoA bunch is shared).
!
! Input:
!   ele     -- ele_struct: Element to track through.
!   param   -- lat_param_struct: Branch parameters.
!
! Output:
!   use_soa -- logical: True if the SoA path is to be used.
!-

function csr_use_soa (ele, param) result (use_soa)

!$ use omp_lib, only: omp_in_parallel
implicit none

type (ele_struct) ele
type (lat_param_struct) param
logical use_soa

!

use_soa = .false.
if (.not. fast_track_enabled()) return
!$ if (omp_in_parallel()) return
if (.not. global_com%mp_threading_is_safe) return
if (bmad_com%spin_tracking_on) return
use_soa = (fast_kind(ele, fast_track_device /= '') /= fast_none$)
if (use_soa .and. fast_kind(ele, fast_track_device /= '') == fast_bend$) use_soa = bend_supported(ele, param, check_fringe = .false.)

end function csr_use_soa

!----------------------------------------------------------------------------
!----------------------------------------------------------------------------
!----------------------------------------------------------------------------
!+
! Subroutine csr_view_particles (particle, v)
!
! Routine to point a csr_particle_view_struct at the coordinates of an array of particles.
!
! Input:
!   particle(:) -- coord_struct: Particles.
!
! Output:
!   v           -- csr_particle_view_struct: View of particle(:).
!-

subroutine csr_view_particles (particle, v)

implicit none

type (coord_struct), target :: particle(:)
type (csr_particle_view_struct) v

!

v%x  => particle%vec(1);  v%px => particle%vec(2)
v%y  => particle%vec(3);  v%py => particle%vec(4)
v%z  => particle%vec(5);  v%pz => particle%vec(6)
v%beta => particle%beta;  v%p0c => particle%p0c;  v%charge => particle%charge
v%state => particle%state;  v%species => particle%species

end subroutine csr_view_particles

!----------------------------------------------------------------------------
!----------------------------------------------------------------------------
!----------------------------------------------------------------------------
!+
! Subroutine csr_view_soa (soa, v)
!
! Routine to point a csr_particle_view_struct at the arrays of a SoA bunch.
!
! Input:
!   soa     -- bunch_soa_struct: SoA bunch.
!
! Output:
!   v       -- csr_particle_view_struct: View of soa.
!-

subroutine csr_view_soa (soa, v)

implicit none

type (bunch_soa_struct), target :: soa
type (csr_particle_view_struct) v

!

v%x  => soa%x(1:soa%n);  v%px => soa%px(1:soa%n)
v%y  => soa%y(1:soa%n);  v%py => soa%py(1:soa%n)
v%z  => soa%z(1:soa%n);  v%pz => soa%pz(1:soa%n)
v%beta => soa%beta(1:soa%n);  v%p0c => soa%p0c(1:soa%n);  v%charge => soa%charge(1:soa%n)
v%state => soa%state(1:soa%n);  v%species => soa%species(1:soa%n)

end subroutine csr_view_soa

!----------------------------------------------------------------------------
!----------------------------------------------------------------------------
!----------------------------------------------------------------------------
!+
! Subroutine csr_eleinfo_cache_begin ()
!
! Routine to start caching the centroid element info used by track1_bunch_csr, in the calling thread,
! until the matching csr_eleinfo_cache_end. The lattice and centroid orbit must not change in between.
! track_bunch brackets its element loop with these. Nested calls are allowed. The cache is cleared at
! every begin and end so an inner bracket never leaves stale info for an outer one.
!-

subroutine csr_eleinfo_cache_begin ()

implicit none

csr_eleinfo_depth = csr_eleinfo_depth + 1
csr_eleinfo_n = -1

end subroutine csr_eleinfo_cache_begin

!----------------------------------------------------------------------------
!----------------------------------------------------------------------------
!----------------------------------------------------------------------------
!+
! Subroutine csr_eleinfo_cache_end ()
!
! Routine to end a csr_eleinfo_cache_begin bracket.
!-

subroutine csr_eleinfo_cache_end ()

implicit none

csr_eleinfo_depth = max(csr_eleinfo_depth - 1, 0)
csr_eleinfo_n = -1

end subroutine csr_eleinfo_cache_end

!----------------------------------------------------------------------------
!----------------------------------------------------------------------------
!----------------------------------------------------------------------------
!+
! Subroutine csr_eleinfo_get (csr, ele, branch, centroid, n, err)
!
! Routine to set csr%eleinfo(0:n) (and the csr_dl tables) from the cache, extending the cache
! as needed. csr%eleinfo may be larger than n. Call csr_eleinfo_put to return it to the cache.
!
! Outside a csr_eleinfo_cache_begin/_end bracket the info is rebuilt every call. Inside one, the cache is
! also dropped if the branch differs, or if the cached centroid or reference position at the element
! being tracked does not match.
!
! Input:
!   csr           -- csr_struct:
!   ele           -- ele_struct: Element being tracked through.
!   branch        -- branch_struct: Branch containing ele.
!   centroid(0:)  -- coord_struct: Beam centroid orbit.
!   n             -- integer: Info is needed for elements 0 through n.
!
! Output:
!   csr           -- csr_struct: csr%eleinfo set.
!   err           -- logical: Set True if there is an error. csr%eleinfo is then not set.
!-

subroutine csr_eleinfo_get (csr, ele, branch, centroid, n, err)

implicit none

type (csr_struct) csr
type (ele_struct) ele
type (branch_struct), target :: branch
type (coord_struct) centroid(0:)
type (csr_ele_info_struct), allocatable :: tmp(:)

integer n, i, ix, n_old
logical err

!

err = .false.

if (.not. allocated(csr_eleinfo_cache) .or. csr_eleinfo_depth == 0) csr_eleinfo_n = -1

if (csr_eleinfo_n >= 0) then
  ix = min(ele%ix_ele, csr_eleinfo_n)
  if (.not. associated(csr_eleinfo_branch, branch)) then
    csr_eleinfo_n = -1
  elseif (any(csr_eleinfo_cache(ix)%orbit1%vec /= centroid(ix)%vec) .or. &
          csr_eleinfo_cache(ix)%ref_floor1%r(1) /= branch%ele(ix)%floor%r(1) .or. &
          csr_eleinfo_cache(ix)%ref_floor1%r(3) /= branch%ele(ix)%floor%r(3)) then
    csr_eleinfo_n = -1
  endif
endif

if (csr_eleinfo_n < 0) csr_eleinfo_branch => branch

if (n > csr_eleinfo_n) then
  ! Grow geometrically so that extending one element at a time is not quadratic.
  if (.not. allocated(csr_eleinfo_cache)) then
    allocate (csr_eleinfo_cache(0:n))
  elseif (ubound(csr_eleinfo_cache, 1) < n) then
    allocate (tmp(0:min(max(n, 2*ubound(csr_eleinfo_cache, 1)), branch%n_ele_track)))
    if (csr_eleinfo_n >= 0) tmp(0:csr_eleinfo_n) = csr_eleinfo_cache(0:csr_eleinfo_n)
    call move_alloc (tmp, csr_eleinfo_cache)
  endif

  n_old = csr_eleinfo_n
  do i = n_old+1, n
    call csr_eleinfo_fill (csr_eleinfo_cache, i, branch, centroid, ele, err)
    if (err) exit
    csr_eleinfo_n = i
  enddo

  if (csr_eleinfo_n > n_old) call csr_dl_extend (csr_eleinfo_cache, n_old+1, csr_eleinfo_n)
  if (err) return
endif

call move_alloc (csr_eleinfo_cache, csr%eleinfo)

end subroutine csr_eleinfo_get

!----------------------------------------------------------------------------
!----------------------------------------------------------------------------
!----------------------------------------------------------------------------
!+
! Subroutine csr_eleinfo_put (csr)
!
! Routine to return csr%eleinfo, set by csr_eleinfo_get, to the cache.
!-

subroutine csr_eleinfo_put (csr)

implicit none

type (csr_struct) csr

if (allocated(csr%eleinfo)) call move_alloc (csr%eleinfo, csr_eleinfo_cache)

end subroutine csr_eleinfo_put

!----------------------------------------------------------------------------
!----------------------------------------------------------------------------
!----------------------------------------------------------------------------
!+
! Subroutine csr_eleinfo_fill (eleinfo, i, branch, centroid, ele, err)
!
! Routine to compute the centroid chord and spline info for element i. Entry i-1 must already be set.
!
! Input:
!   eleinfo(0:)   -- csr_ele_info_struct: Info array.
!   i             -- integer: Element index.
!   branch        -- branch_struct: Lattice branch.
!   centroid(0:)  -- coord_struct: Beam centroid orbit.
!   ele           -- ele_struct: Element being tracked through. Used for error messages.
!
! Output:
!   eleinfo(i)    -- csr_ele_info_struct: Element info.
!   err           -- logical: Set True if there is an error.
!-

subroutine csr_eleinfo_fill (eleinfo, i, branch, centroid, ele, err)

implicit none

type (csr_ele_info_struct), target :: eleinfo(0:)
type (csr_ele_info_struct), pointer :: ei
type (branch_struct), target :: branch
type (coord_struct) centroid(0:)
type (ele_struct) ele
type (ele_struct), pointer :: s_ele
type (floor_position_struct) floor

real(rp) vec(6), theta_chord, theta0, theta1
integer i
logical err, parallel0, parallel1

character(*), parameter :: r_name = 'track1_bunch_csr'

!

err = .false.

ei => eleinfo(i)
ei%ele => branch%ele(i)  ! Pointer to the P' element
s_ele => ei%ele
ei%ref_floor1 = branch%ele(i)%floor
ei%ref_floor1%r(2) = 0  ! Make sure in horizontal plane

ei%orbit1 = centroid(i)
vec = ei%orbit1%vec
floor%r = [vec(1), vec(3), s_ele%value(l$)]
ei%floor1 = coords_local_curvilinear_to_floor (floor, s_ele)
ei%floor1%r(2) = 0  ! Make sure in horizontal plane
! The 1d-14 is inserted to avoid 0/0 error at the beginning of an e_gun.
ei%floor1%theta = s_ele%floor%theta + asin(vec(2) / (1.0_rp + 1d-14 + vec(6)))

if (i == 0) then
  ei%ref_floor0 = ei%ref_floor1
  ei%floor0   = ei%floor1
  ei%orbit0   = ei%orbit1
else
  ei%ref_floor0 = eleinfo(i-1)%ref_floor1
  ei%floor0   = eleinfo(i-1)%floor1
  ei%orbit0   = eleinfo(i-1)%orbit1
endif

theta_chord = atan2(ei%floor1%r(1)-ei%floor0%r(1), ei%floor1%r(3)-ei%floor0%r(3))
ei%theta_chord = theta_chord

! An element with a negative step length (EG off-center beam in a patch which just has an x-pitch), can
! have floor%theta and theta_chord 180 degress off. Hence, restrict theta0 & theta1 to be within [-pi/2,pi/2]
theta0 = modulo2(ei%floor0%theta - theta_chord, pi/2)
theta1 = modulo2(ei%floor1%theta - theta_chord, pi/2)
ei%L_chord = sqrt((ei%floor1%r(1)-ei%floor0%r(1))**2 + (ei%floor1%r(3)-ei%floor0%r(3))**2)
if (abs(ei%L_chord) < 1d-8) then   ! 1d-8 is rather arbitrary.
  ei%spline = spline_struct()
  ei%dL_s = 0
  return
endif

! Match elements offsets are ignored so essentially they are like markers.
! Reset explicitly since cache entries are reused.
if (s_ele%key == match$) then
  ei%spline = spline_struct()
  ei%dL_s = 0
  return
endif

! With a negative step length, %L_chord is negative
parallel0 = (abs(modulo2(ei%floor0%theta - theta_chord, pi)) < pi/2)
parallel1 = (abs(modulo2(ei%floor1%theta - theta_chord, pi)) < pi/2)
if (parallel0 .neqv. parallel1) then
  call out_io (s_fatal$, r_name, 'VERY CONFUSED CSR CALCULATION! PLEASE SEEK HELP ' // ele%name)
  if (global_com%exit_on_error) call err_exit
  err = .true.
  return
endif
if (.not. parallel0) ei%L_chord = -ei%L_chord

ei%spline = create_a_spline ([0.0_rp, 0.0_rp], [ei%L_chord, 0.0_rp], theta0, theta1)
ei%dL_s = dspline_len(0.0_rp, ei%L_chord, ei%spline)

end subroutine csr_eleinfo_fill

!----------------------------------------------------------------------------
!----------------------------------------------------------------------------
!----------------------------------------------------------------------------
!+
! Subroutine csr_bin_view (ele, v, csr, err_flag, phase)
!
! Routine to bin the particles longitudinally in s. 
!
! To avoid noise in the calculation, every particle is considered to have a 
! triangular distribution with a base length  given by
!   space_charge_com%particle_bin_span * csr%dz_slice.
! That is, particles will, in general, overlap multiple bins. 
!
! Input:
!   ele                  -- ele_struct: Element being tracked through.
!   v                    -- csr_particle_view_struct: View of the particles (csr_view_particles or csr_view_soa).
!   phase                -- integer, optional: With a resident device bunch, 1: only the layout (z range, bin
!                             edges), the binning left running on the device; 2: the rest. Default: both.
!
! Other:
!   space_charge_com     -- space_charge_common_struct: Space charge/CSR common block
!     %n_bin                 -- Number of bins.
!     %particle_bin_span     -- Particle length / dz_slice. 
!
! Output:
!   csr                  -- csr_struct: The bin structure.
!     %dz_slice             -- Bin longitudinal length
!     %slice(1:)            -- Array of bins.
!   err_flag             -- logical: Set True if there is an error.
!-

subroutine csr_bin_view (ele, v, csr, err_flag, phase)

!$ use omp_lib
implicit none

type (ele_struct) ele
type (csr_particle_view_struct) v
type (csr_struct), target :: csr
type (csr_bunch_slice_struct), pointer :: slice

real(rp) z_center, z_max, dz, c_tot, n_tot
real(rp), save :: z_min, dz_particle, z_maxval, z_minval   ! Saved for phase 2 (check_device_bins).
real(rp) zp_center, zp0, zp1, zb0, zb1, charge, overlap_fraction, charge_tot, sig_x_ave, sig_y_ave, f
integer i, j, n, ix0, ib, ib2, ib_center, n_bin_eff, n_bin, pbs

! Per-block bin sums (added in block order). Per-particle bin weights (reused by the width pass) and
! first bin index point into csr_bin_ovl and csr_bin_ix0 (threadprivate, so not usable directly by
! the worker threads).
real(rp), allocatable :: acc(:,:,:), zb0s(:), zb1s(:), x0s(:), y0s(:), dsums(:,:), dsums2(:,:)
real(rp), pointer, contiguous :: ovl(:,:)
integer, pointer, contiguous :: ix0s(:)
real(rp) :: inv_dz2, x_abs, y_abs, q_abs
integer :: nt, it, ph
integer, save :: n_live_d
integer, optional :: phase
integer, parameter :: bin_block = 8192

logical err_flag, use_dev, done, lite
logical, save :: chk_init = .false., chk_on = .false.
character(8) val

character(*), parameter :: r_name = 'csr_bin_view'

! Init bins...
! The left edge of csr%slice(1) is at z_min
! The right edge of csr%slice(n_bin) is at z_max
! The first and last bins are empty.

err_flag = .false.

if (ele%space_charge_method /= slice$ .and. ele%csr_method /= one_dim$) return

n_bin_eff = space_charge_com%n_bin - 2 - (space_charge_com%particle_bin_span + 1)
if (n_bin_eff < 1) then
  call out_io (s_abort$, r_name, 'NUMBER OF CSR BINS TOO SMALL: \i0\ ', &
              'MUST BE GREATER THAN 3 + PARTICLE_BIN_SPAN.', i_array = [space_charge_com%n_bin])
  if (global_com%exit_on_error) call err_exit
  v%state = lost$
  err_flag = .true.
  return
endif

n_bin = space_charge_com%n_bin
pbs = space_charge_com%particle_bin_span
ph = integer_option(0, phase)

! With a resident device bunch the extent, the bin layout, the bin sums and the widths come from the
! device (the layout is laid out on the device in float32; the host uses those values). Without slice
! space charge only the charge sums are needed (x0, y0 and the widths are for its kicks).

use_dev = bunch_device_resident()
if (.not. chk_init) then
  call get_environment_variable ('BMAD_DEVICE_CSR_CHECK', val)
  chk_on = (val == '1');  chk_init = .true.
endif
lite = (ele%space_charge_method /= slice$ .and. .not. chk_on)

if (ph /= 2) then
if (use_dev) then
  call bunch_device_csr_layout (csr_soa, n_bin, pbs, n_bin_eff, lite, z_minval, z_maxval, x_abs, y_abs, n_live_d, q_abs, &
                                                          z_min, csr%dz_slice, dz_particle, done)
  if (.not. done) then
    call out_io (s_error$, r_name, 'Device CSR binning failed; bins are undefined.')
    err_flag = .true.
    return
  endif
  if (n_live_d < n_bin) then
    call out_io (s_error$, r_name, 'NUMBER OF LIVE PARTICLES: \i0\ ', &
                          'LESS THAN NUMBER OF BINS FOR CSR CALC.', &
                          'AT ELEMENT: ' // trim(ele%name) // '  [# \i0\] ', &
                          i_array = [n_live_d, ele%ix_ele ])
    err_flag = .true.
    return
  endif
  dz = z_maxval - z_minval
  z_center = (z_maxval + z_minval) / 2
  z_max = z_min + n_bin * csr%dz_slice
else
  call z_range (z_minval, z_maxval)
  dz = z_maxval - z_minval
  csr%dz_slice = dz / n_bin_eff
  csr%dz_slice = 1.0000001 * csr%dz_slice     ! to prevent round off problems
  z_center = (z_maxval + z_minval) / 2
  z_min = z_center - n_bin * csr%dz_slice / 2
  z_max = z_center + n_bin * csr%dz_slice / 2
  dz_particle = pbs * csr%dz_slice
endif

if (dz == 0) then
  call out_io (s_fatal$, r_name, 'LONGITUDINAL WIDTH OF BEAM IS ZERO!')
  if (global_com%exit_on_error) call err_exit
  err_flag = .true.
  return
endif

! allocate memeory for the bins

if (allocated(csr%slice)) then
  if (size(csr%slice, 1) < space_charge_com%n_bin) deallocate (csr%slice)
endif

if (.not. allocated(csr%slice)) &
    allocate (csr%slice(space_charge_com%n_bin), csr%kick1(-space_charge_com%n_bin:space_charge_com%n_bin))

csr%slice(:) = csr_bunch_slice_struct()  ! Zero everything

! Fill in some z information

do i = 1, space_charge_com%n_bin
  csr%slice(i)%z0_edge  = z_min + (i - 1) * csr%dz_slice
  csr%slice(i)%z_center = csr%slice(i)%z0_edge + csr%dz_slice / 2
  csr%slice(i)%z1_edge  = csr%slice(i)%z0_edge + csr%dz_slice
enddo

! Compute the particle distribution center in each bin

! The contribution to the charge in a bin from a particle is computed from the overlap
! between the particle and the bin.

if (use_dev .and. ph == 1) return
endif

inv_dz2 = 1.0_rp / dz_particle**2

! Bin sums are accumulated per block of bin_block particles and the blocks added in order, so the
! result does not depend on the number of threads.

n = size(v%z)
nt = (n + bin_block - 1) / bin_block
allocate (zb0s(n_bin), zb1s(n_bin), x0s(n_bin), y0s(n_bin))
zb0s = csr%slice(1:n_bin)%z0_edge
zb1s = csr%slice(1:n_bin)%z1_edge

if (use_dev) then
  allocate (dsums(4, n_bin), dsums2(2, n_bin))
  call bunch_device_csr_sums (n_bin, dsums, dsums2, done)
  if (.not. done) then
    call out_io (s_error$, r_name, 'Device CSR binning failed; bins are undefined.')
    err_flag = .true.
    return
  endif
  do ib = 1, n_bin
    csr%slice(ib)%n_particle = dsums(1, ib)
    csr%slice(ib)%charge = dsums(2, ib)
    csr%slice(ib)%x0 = dsums(3, ib)
    csr%slice(ib)%y0 = dsums(4, ib)
  enddo
  call check_device_bins ()
else
  allocate (acc(4, n_bin, 0:nt-1))
  if (allocated(csr_bin_ovl)) then
    if (size(csr_bin_ovl, 1) /= pbs+2 .or. size(csr_bin_ovl, 2) < n) deallocate (csr_bin_ovl, csr_bin_ix0)
  endif
  if (.not. allocated(csr_bin_ovl)) allocate (csr_bin_ovl(0:pbs+1, n), csr_bin_ix0(n))
  ovl => csr_bin_ovl
  ix0s => csr_bin_ix0

  call bin_weights ()

  !$OMP parallel do private(it) if (n_bin * nt > 100000)
  do ib = 1, n_bin
    do it = 0, nt-1
      csr%slice(ib)%n_particle = csr%slice(ib)%n_particle + acc(1, ib, it)
      csr%slice(ib)%charge = csr%slice(ib)%charge + acc(2, ib, it)
      csr%slice(ib)%x0 = csr%slice(ib)%x0 + acc(3, ib, it)
      csr%slice(ib)%y0 = csr%slice(ib)%y0 + acc(4, ib, it)
    enddo
  enddo
  !$OMP end parallel do
endif

do ib = 1, space_charge_com%n_bin
  if (ib /= 1) csr%slice(ib)%edge_dcharge_density_dz = (csr%slice(ib)%charge - csr%slice(ib-1)%charge) / csr%dz_slice**2
  if (ib == 1) then
    csr%slice(ib)%dcharge_density_dz = (csr%slice(ib+1)%charge - csr%slice(ib)%charge) / csr%dz_slice**2
  elseif (ib == space_charge_com%n_bin) then
    csr%slice(ib)%dcharge_density_dz = (csr%slice(ib)%charge - csr%slice(ib-1)%charge) / csr%dz_slice**2
  else
    csr%slice(ib)%dcharge_density_dz = (csr%slice(ib+1)%charge - csr%slice(ib-1)%charge) / (2 * csr%dz_slice**2)
  endif

  if (csr%slice(ib)%charge == 0) cycle
  csr%slice(ib)%x0 = csr%slice(ib)%x0 / csr%slice(ib)%charge
  csr%slice(ib)%y0 = csr%slice(ib)%y0 / csr%slice(ib)%charge
enddo

csr%x0_bunch = sum(csr%slice%x0 * csr%slice%charge) / sum(csr%slice%charge)
csr%y0_bunch = sum(csr%slice%y0 * csr%slice%charge) / sum(csr%slice%charge)

! Compute the particle distribution sigmas in each bin.
! Abs(x-x0) is used instead of the usual formula involving (x-x0)^2 to lessen the effect
! of non-Gaussian tails.

x0s = csr%slice(1:n_bin)%x0
y0s = csr%slice(1:n_bin)%y0

if (use_dev) then
  do ib = 1, n_bin
    csr%slice(ib)%sig_x = dsums2(1, ib)
    csr%slice(ib)%sig_y = dsums2(2, ib)
  enddo
else
  call bin_widths ()

  !$OMP parallel do private(it) if (n_bin * nt > 100000)
  do ib = 1, n_bin
    do it = 0, nt-1
      csr%slice(ib)%sig_x = csr%slice(ib)%sig_x + acc(1, ib, it)
      csr%slice(ib)%sig_y = csr%slice(ib)%sig_y + acc(2, ib, it)
    enddo
  enddo
  !$OMP end parallel do
endif

charge_tot = 0;  sig_x_ave = 0;  sig_y_ave = 0
f = sqrt(pi/2)  ! This corrects for the fact that |x - x0| is used instead of (x - x0)^2 to compute the sigma.
do ib = 1, space_charge_com%n_bin
  slice => csr%slice(ib)
  if (slice%n_particle < space_charge_com%sc_min_in_bin) cycle
  slice%sig_x = f * slice%sig_x / slice%charge
  slice%sig_y = f * slice%sig_y / slice%charge
  charge_tot = charge_tot + slice%charge
  sig_x_ave = slice%sig_x * slice%charge
  sig_y_ave = slice%sig_y * slice%charge
enddo

if (charge_tot == 0) then   ! Not enough particles for calc
  csr%slice%sig_x = 1  ! Something large
  csr%slice%sig_y = 1  ! Something large
  return
endif

sig_x_ave = sig_x_ave / charge_tot
sig_y_ave = sig_y_ave / charge_tot

! At the ends, for bins where there are not enough particles to calculate sigma, use
! the sigmas of nearest bin that has a valid sigmas

do ib = space_charge_com%n_bin/2, space_charge_com%n_bin
  slice => csr%slice(ib)
  if (slice%n_particle < space_charge_com%sc_min_in_bin) then
    slice%sig_x = csr%slice(ib-1)%sig_x
    slice%sig_y = csr%slice(ib-1)%sig_y
  else
    if (slice%sig_x < sig_x_ave * space_charge_com%lsc_sigma_cutoff) slice%sig_x = sig_x_ave * space_charge_com%lsc_sigma_cutoff
    if (slice%sig_y < sig_y_ave * space_charge_com%lsc_sigma_cutoff) slice%sig_y = sig_y_ave * space_charge_com%lsc_sigma_cutoff
  endif
enddo

do ib = space_charge_com%n_bin/2, 1, -1
  slice => csr%slice(ib)
  if (slice%n_particle < space_charge_com%sc_min_in_bin) then
    slice%sig_x = csr%slice(ib+1)%sig_x
    slice%sig_y = csr%slice(ib+1)%sig_y
  else
    if (slice%sig_x < sig_x_ave * space_charge_com%lsc_sigma_cutoff) slice%sig_x = sig_x_ave * space_charge_com%lsc_sigma_cutoff
    if (slice%sig_y < sig_y_ave * space_charge_com%lsc_sigma_cutoff) slice%sig_y = sig_y_ave * space_charge_com%lsc_sigma_cutoff
  endif
enddo



!------------------------------------------------------------------------
contains

!------------------------------------------------------------------------
! BMAD_DEVICE_CSR_CHECK=1: compare the device bin sums with the CPU binning of the same bunch (debug).

subroutine check_device_bins ()

real(rp), allocatable :: cpu(:,:)
real(rp) zlo, zhi, dmax(4), cmax(4)
integer ib, it, k, ibmax(4)
logical, save :: init = .false., on = .false.
integer, save :: n_done = 0, n_step_chk = 0
character(8) val

if (.not. init) then
  call get_environment_variable ('BMAD_DEVICE_CSR_CHECK', val)
  on = (val == '1')
  init = .true.
endif
if (.not. on .or. n_done >= 40) return

call bunch_device_sync_host (csr_soa)
call z_range (zlo, zhi)
if (.not. allocated(acc)) allocate (acc(4, n_bin, 0:nt-1))
if (allocated(csr_bin_ovl)) then
  if (size(csr_bin_ovl, 1) /= pbs+2 .or. size(csr_bin_ovl, 2) < n) deallocate (csr_bin_ovl, csr_bin_ix0)
endif
if (.not. allocated(csr_bin_ovl)) allocate (csr_bin_ovl(0:pbs+1, n), csr_bin_ix0(n))
ovl => csr_bin_ovl
ix0s => csr_bin_ix0
call bin_weights ()
allocate (cpu(4, n_bin))
cpu = 0
do ib = 1, n_bin
  do it = 0, nt-1
    cpu(:, ib) = cpu(:, ib) + acc(:, ib, it)
  enddo
enddo
dmax = 0;  cmax = 0;  ibmax = 0
do ib = 1, n_bin
  do k = 1, 4
    cmax(k) = max(cmax(k), abs(cpu(k, ib)))
    if (abs(cpu(k, ib) - dsums(k, ib)) > dmax(k)) then
      dmax(k) = abs(cpu(k, ib) - dsums(k, ib));  ibmax(k) = ib
    endif
  enddo
enddo
n_step_chk = n_step_chk + 1
if (all(dmax / max(cmax, tiny(1.0_rp)) < 1.0e-4_rp) .and. abs(zlo - z_minval) + abs(zhi - z_maxval) < 1e-6 * (zhi - zlo) .and. n_live_d == count(v%state == alive$)) return
n_done = n_done + 1
print '(a, i0, a, a, a, 2es16.8, a, 2es16.8, a, 2i9)', 'csr check step ', n_step_chk, ' ', trim(ele%name), ': z range cpu ', zlo, zhi, '  dev ', z_minval, z_maxval, '  n_live cpu/dev ', count(v%state == alive$), n_live_d
print '(a, 3es16.8, i8, i6)', '   layout z_min, dz_slice, dz_particle, n_live, n_bin: ', z_min, csr%dz_slice, dz_particle, n_live_d, n_bin
print '(a, 4es12.3, a, 4i6)', '   max |dev - cpu| / max|cpu| (n, q, xq, yq): ', dmax / max(cmax, tiny(1.0_rp)), '   at bins ', ibmax
do k = 1, 4
  ib = max(ibmax(k), 1)
  print '(a, i0, a, i0, 2es16.8)', '   component ', k, ' bin ', ib, cpu(k, ib), dsums(k, ib)
enddo

end subroutine check_device_bins


! Note: The view's arrays are used through v rather than passed as array arguments: for a view of
! bunch%particle(:) they are pointers to a component of a derived type array, which gfortran does not
! pass correctly to assumed-shape dummies (elements are read contiguously instead of with the
! derived type stride).

! Min and max of z over live particles (as maxval/minval with a mask).

subroutine z_range (z_lo, z_hi)
real(rp) z_lo, z_hi
integer i
z_lo = huge(z_lo);  z_hi = -huge(z_hi)
!$OMP parallel do reduction(min:z_lo) reduction(max:z_hi) if (size(v%z) > 10000)
do i = 1, size(v%z)
  if (v%state(i) /= alive$) cycle
  z_lo = min(z_lo, v%z(i))
  z_hi = max(z_hi, v%z(i))
enddo
!$OMP end parallel do
end subroutine z_range

! Overlap of each particle's triangular distribution with bins ix0s(i)+j, j = 0..pbs+1, stored in
! ovl(j, i), and the per-block sums of overlap, charge, x*charge and y*charge in acc(1:4, :, block).
! The overlaps are selected with merge rather than branches: whether a bin overlaps a half of the
! triangle is close to random from particle to particle, so branches mispredict often. Blocks are
! scheduled dynamically (each block has its own sums so the result does not depend on the schedule).

subroutine bin_weights ()
real(rp) zp_center, zp0, zp1, zb0, zb1, z1_over, z2_over, overlap, charge
integer i, j, ib, ix0, it

!$OMP parallel do private(it, i, j, ib, ix0, zp_center, zp0, zp1, zb0, zb1, z1_over, z2_over, overlap, charge) &
!$OMP schedule(dynamic)
do it = 0, nt-1
acc(:, :, it) = 0
do i = it * bin_block + 1, min((it + 1) * bin_block, size(v%z))
  if (v%state(i) /= alive$) cycle
  zp_center = v%z(i)
  zp0 = zp_center - dz_particle / 2
  zp1 = zp_center + dz_particle / 2
  ix0 = nint((zp0 - z_min) / csr%dz_slice)
  ix0s(i) = ix0
  do j = 0, pbs+1
    ib = j + ix0
    zb0 = zb0s(ib)
    zb1 = zb1s(ib)
    z1_over = max(zp0, zb0)
    z2_over = min(zp_center, zb1)
    overlap = merge(2 * ((z2_over - zp0)**2 - (z1_over - zp0)**2) * inv_dz2, 0.0_rp, z2_over > z1_over)
    z1_over = max(zp_center, zb0)
    z2_over = min(zp1, zb1)
    overlap = merge(overlap + 2 * ((z1_over - zp1)**2 - (z2_over - zp1)**2) * inv_dz2, overlap, z2_over > z1_over)
    ovl(j, i) = overlap
    acc(1, ib, it) = acc(1, ib, it) + overlap
    charge = overlap * v%charge(i)
    acc(2, ib, it) = acc(2, ib, it) + charge
    acc(3, ib, it) = acc(3, ib, it) + v%x(i) * charge
    acc(4, ib, it) = acc(4, ib, it) + v%y(i) * charge
  enddo
enddo
enddo
!$OMP end parallel do
end subroutine bin_weights

! Per-block sums of |x - x0| * charge and |y - y0| * charge in acc(1:2, :, block), using ovl.

subroutine bin_widths ()
real(rp) charge
integer i, j, ib, it

!$OMP parallel do private(it, i, j, ib, charge) schedule(dynamic)
do it = 0, nt-1
acc(1:2, :, it) = 0
do i = it * bin_block + 1, min((it + 1) * bin_block, size(v%z))
  if (v%state(i) /= alive$) cycle
  do j = 0, pbs+1
    ib = j + ix0s(i)
    charge = ovl(j, i) * v%charge(i)
    acc(1, ib, it) = acc(1, ib, it) + abs(v%x(i) - x0s(ib)) * charge
    acc(2, ib, it) = acc(2, ib, it) + abs(v%y(i) - y0s(ib)) * charge
  enddo
enddo
enddo
!$OMP end parallel do
end subroutine bin_widths

end subroutine csr_bin_view

!----------------------------------------------------------------------------
!----------------------------------------------------------------------------
!----------------------------------------------------------------------------
!+
! Subroutine csr_bin_kicks (ele, ds_kick_pt, csr, err_flag)
!
! Routine to cache intermediate values needed for the csr calculations.
!
! Input:
!   ele          -- ele_struct: Element being tracked through.
!   ds_kick_pt   -- real(rp): Distance between the beginning of the element we are
!                    tracking through and the kick point (which is within this element).
!   csr          -- csr_struct: 
!
! Output:
!   csr          -- csr_struct: 
!     %kick1(:)          -- CSR kick calculation bin array. 
!     %slice(:)%kick_csr -- Integrated kick
!   err_flag     -- logical: Set True if there is an error. False otherwise
!-

subroutine csr_bin_kicks (ele, ds_kick_pt, csr, err_flag, phase)

implicit none

type (ele_struct) ele
type (csr_struct), target :: csr
type (branch_struct), pointer :: branch

real(rp) ds_kick_pt, coef

integer i, n_bin, m_fft, ph
integer, optional :: phase
logical err_flag

! Contiguous arrays for vectorized convolution
real(rp), allocatable :: I_int_arr(:), edge_dcharge_arr(:), image_kick_arr(:), charge_arr(:)

! FFT workspace for O(n_bin * log(n_bin)) convolution
complex(rp), allocatable :: fft_a(:), fft_b(:)

character(16) :: r_name = 'csr_bin_kicks'

! The kick point P is fixed.
! Loop over all kick1 bins and compute the kick.
! When y_source == 0 (no image charges), only positive bins contribute to CSR kick
! (source behind kicked particle). Negative bins have dz <= 0 and I_csr returns 0.

err_flag = .false.
ph = integer_option(0, phase)

! The source point of each bin is searched for starting from the source element of the previous bin.
! The bins are split into chunks of csr_kick_chunk that are done in parallel, each starting its
! search at the kick element. The chunks do not depend on the number of threads. The point found
! does not depend on where the search starts except at the round-off level (s_source_calc's guards
! at element ends). I_csr needs the previous bin's I_csr so it is evaluated afterwards.

! phase 1 (y_source = 0 only): the source points and I_csr, which need the bin width but not the bin
! charges; phase 2: the rest. The default is both.

if (csr%y_source == 0) then
  ! CSR only: skip negative bins since I_csr = 0 for dz_particles <= 0
  if (ph /= 2) then
    call source_points (1, ubound(csr%kick1, 1));  if (err_flag) return
    do i = 1, ubound(csr%kick1, 1)
      call I_csr (csr%kick1(i), i, csr)
    enddo
  endif
  if (ph == 1) return

else
  ! Image charges: need full range for both positive and negative separations
  call source_points (lbound(csr%kick1, 1), ubound(csr%kick1, 1));  if (err_flag) return
  !$OMP parallel do if (size(csr%kick1) > 2 * csr_kick_chunk)
  do i = lbound(csr%kick1, 1), ubound(csr%kick1, 1)
    call image_charge_kick_calc (csr%kick1(i), csr)
  enddo
  !$OMP end parallel do
endif

!

coef = csr%actual_track_step * classical_radius(csr%species) / &
                              (csr%rel_mass * e_charge * abs(charge_of(csr%species)) * csr%gamma)
n_bin = space_charge_com%n_bin

! CSR & Image charge kick
! Use contiguous arrays for vectorized convolution instead of strided struct access.

if (csr%y_source == 0) then
  if (ele%csr_method == one_dim$) then
    allocate(I_int_arr(n_bin), edge_dcharge_arr(n_bin))
    do i = 1, n_bin
      I_int_arr(i) = csr%kick1(i)%I_int_csr
      edge_dcharge_arr(i) = csr%slice(i)%edge_dcharge_density_dz
    enddo

    ! FFT-based linear convolution: O(n_bin * log(n_bin)) instead of O(n_bin^2).
    ! kick_csr(i) = coef * sum_{k=1}^{i} I_int_arr(k) * edge_dcharge_arr(i+1-k)
    ! This equals the first n_bin elements of the linear convolution of I_int_arr with edge_dcharge_arr.
    ! Zero-pad to avoid circular convolution artifacts.
    m_fft = 1
    do while (m_fft < 2 * n_bin)
      m_fft = m_fft * 2
    enddo

    allocate(fft_a(m_fft), fft_b(m_fft))
    fft_a = (0.0_rp, 0.0_rp)
    fft_b = (0.0_rp, 0.0_rp)
    do i = 1, n_bin
      fft_a(i) = cmplx(I_int_arr(i), 0.0_rp, rp)
      fft_b(i) = cmplx(edge_dcharge_arr(i), 0.0_rp, rp)
    enddo

    call fft_1d(fft_a, -1)
    call fft_1d(fft_b, -1)
    fft_a = fft_a * fft_b
    call fft_1d(fft_a, 1)

    do i = 1, n_bin
      csr%slice(i)%kick_csr = coef * real(fft_a(i), rp) / m_fft
    enddo

    deallocate(fft_a, fft_b, I_int_arr, edge_dcharge_arr)
  endif

else  ! Image charge
  allocate(image_kick_arr(-n_bin:n_bin), charge_arr(n_bin))
  do i = -n_bin, n_bin
    image_kick_arr(i) = csr%kick1(i)%image_kick_csr
  enddo
  do i = 1, n_bin
    charge_arr(i) = csr%slice(i)%charge
  enddo
  do i = 1, n_bin
    csr%slice(i)%kick_csr = csr%slice(i)%kick_csr + coef * &
                  dot_product(image_kick_arr(i-1:i-n_bin:-1), charge_arr(1:n_bin))
  enddo
  deallocate(image_kick_arr, charge_arr)
endif

! Longitudinal space charge kick
! Note: image charges do not contribute to LSC.

if (ele%space_charge_method == slice$ .and. csr%y_source == 0) then
  call lsc_kick_params_calc (ele, csr)
endif

!------------------------------------------------------------------------
contains

subroutine source_points (i_lo, i_hi)

integer i_lo, i_hi, ic, i0, i1, ii
real(rp) dr_m(3)
logical err_any, err1

err_any = .false.
!$OMP parallel do private(ic, i0, i1, ii, dr_m, err1) reduction(.or.:err_any) schedule(dynamic) &
!$OMP   copyin(csr_dl_theta, csr_dl_mom, csr_dl_blk_min, csr_dl_blk_max) if (i_hi - i_lo + 1 > 2 * csr_kick_chunk)
do ic = 0, (i_hi - i_lo) / csr_kick_chunk
  i0 = i_lo + ic * csr_kick_chunk
  i1 = min(i0 + csr_kick_chunk - 1, i_hi)
  do ii = i0, i1
    csr%kick1(ii)%dz_particles = ii * csr%dz_slice
    if (ii == i0) then
      csr%kick1(ii)%ix_ele_source = csr%ix_ele_kick
      dr_m = 0
    else
      csr%kick1(ii)%ix_ele_source = csr%kick1(ii-1)%ix_ele_source
    endif
    err1 = .false.
    csr%kick1(ii)%s_chord_source = s_source_calc(csr%kick1(ii), csr, err1, dr_m)
    if (err1) then
      err_any = .true.
      exit
    endif
  enddo
enddo
!$OMP end parallel do
err_flag = err_any

end subroutine source_points

end subroutine csr_bin_kicks
  
!----------------------------------------------------------------------------
!----------------------------------------------------------------------------
!----------------------------------------------------------------------------
!+
! Function s_source_calc (kick1, csr, err_flag, dr_match) result (s_source)
!
! Routine to calculate the distance between source and kick points.
!
! Input:
!   kick1         -- csr_kick1_struct:
!   csr           -- csr_struct:
!   dr_match(3)   -- real(rp): Discontinuity factor if there is a match element between source and kick elements.
!
! Output:
!   s_source      -- real(rp): source s-position.
!   kick1         -- csr_kick1_struct:
!   err_flag      -- logical: Set True if there is an error. Untouched otherwise.
!   dr_match(3)   -- real(rp): Discontinuity factor if there is a match element between source and kick elements.
!-

function s_source_calc (kick1, csr, err_flag, dr_match) result (s_source)

implicit none

type (csr_kick1_struct), target :: kick1
type (csr_struct), target :: csr
type (csr_ele_info_struct), pointer :: einfo_s, einfo_k
type (floor_position_struct), pointer :: fk, f0, fs
type (ele_struct), pointer :: ele

real(rp) a, b, c, dz, s_source, beta2, L0, Lz, ds_source
real(rp) z0, z1, sz_kick, sz0, Lsz0, ddz0, ddz1
real(rp), target :: dr_match(3)

integer i, last_step, status
logical err_flag

character(*), parameter :: r_name = 's_source_calc'

! Each interation of the loop looks for a possible source point in the lattice element with 
! index kick1%ix_ele_source. If found, return. If not, move on to another element

dz = kick1%dz_particles   ! Target distance.
beta2 = csr%beta**2
last_step = 0
s_source = 0        ! To prevent uninitalized complaints from the compiler.

! Set state for the ddz_calc_csr callback (see module header). kick1, csr, dr_match have fixed
! addresses; einfo_s is a pointer that is reassigned below so csr_einfo_s_ptr is reset after each.
csr_kick1_ptr => kick1
csr_csr_ptr => csr
csr_dr_match_ptr => dr_match

do

  einfo_s => csr%eleinfo(kick1%ix_ele_source)
  csr_einfo_s_ptr => einfo_s

  ! If at beginning of lattice assume an infinite drift.
  ! s_source will be negative

  if (kick1%ix_ele_source == 0) then
    fk => csr%floor_k
    fs => kick1%floor_s
    f0 => einfo_s%floor1

    L0 = sqrt((fk%r(1) - f0%r(1))**2 + (fk%r(3) - f0%r(3))**2 + csr%y_source**2)
    ! L_z is the z-component from lat start to the kick point.
    Lz = (fk%r(1) - f0%r(1)) * sin(f0%theta) + (fk%r(3) - f0%r(3)) * cos(f0%theta) 
    ! Lsz0 is Ls from the lat start to the kick point
    Lsz0 = dspline_len(0.0_rp, csr%s_chord_kick, csr%eleinfo(csr%ix_ele_kick)%spline) + csr%s_chord_kick
    do i = 1, csr%ix_ele_kick - 1
      Lsz0 = Lsz0 + csr%eleinfo(i)%dL_s + csr%eleinfo(i)%L_chord
    enddo

    a = 1/csr%gamma2
    b = 2 * (Lsz0 - dz - beta2 * Lz)
    c = (Lsz0 - dz)**2 - beta2 * L0**2
    ds_source = -(-b + sqrt(b**2 - 4 * a * c)) / (2 * a)
    s_source = einfo_s%ele%s + ds_source

    fs%r = [f0%r(1) + ds_source * sin(f0%theta), csr%y_source, f0%r(3) + ds_source * cos(f0%theta)]
    fs%theta = f0%theta
    kick1%L_vec = fk%r - fs%r
    kick1%L = sqrt(dot_product(kick1%L_vec, kick1%L_vec))
    kick1%dL = lsz0 - ds_source - kick1%L  ! Remember s_source is negative
    kick1%theta_L = atan2(kick1%L_vec(1), kick1%L_vec(3))
    kick1%theta_sl = f0%theta - kick1%theta_L
    einfo_k => csr%eleinfo(csr%ix_ele_kick)
    kick1%theta_lk = kick1%theta_L - (spline1(einfo_k%spline, csr%s_chord_kick, 1) + einfo_k%theta_chord)
    return
  endif

  ! Match elements can have an orbit discontinuity which is non-physical.
  ! So if there is a match element then shift the orbit using dr_match to remove the discontinuity.
  ! Any angle discontinuity is ignored.

  ele => einfo_s%ele

  if (ele%key == floor_shift$) then
    call out_io (s_fatal$, r_name, &
        'CSR CALC IS NOT ABLE TO HANDLE A FLOOR_SHIFT ELEMENT: ' // ele%name, &
        'WHILE TRACKING THROUGH ELEMENT: ' // csr%kick_ele%name)
    if (global_com%exit_on_error) call err_exit
    err_flag = .true.
    return
  endif

  ! Look at ends of the source element and check if the source point is within the element or not.
  ! Generally dz decreases with increasing s but this may not be true for patch elements.

  ddz0 = ddz_calc_csr(0.0_rp, status)
  ddz1 = ddz_calc_csr(einfo_s%L_chord, status)

  ! The guards take the source point to be at the element end. ddz_calc_csr is evaluated there again
  ! so that kick1 (floor_s, L_vec, ...) describes that point.

  if (last_step == -1 .and. ddz1 > 0) then  ! Roundoff error is causing ddz1 to be positive.
    ddz1 = ddz_calc_csr(einfo_s%L_chord, status)
    s_source = einfo_s%L_chord
    return
  endif

  if (last_step == 1 .and. ddz0 < 0) then  ! Roundoff error is causing ddz0 to be negative.
    ddz0 = ddz_calc_csr(0.0_rp, status)
    s_source = 0
    return
  endif

  if (ddz0 < 0 .and. ddz1 < 0) then
    if (last_step == 1) exit       ! Round off error can cause problems
    last_step = -1
    kick1%ix_ele_source = kick1%ix_ele_source - 1

    einfo_s => csr%eleinfo(kick1%ix_ele_source)
    csr_einfo_s_ptr => einfo_s
    if (einfo_s%ele%key == match$) then
      dr_match = einfo_s%floor1%r - einfo_s%floor0%r ! discontinuity in x.
      kick1%ix_ele_source = kick1%ix_ele_source - 1
    endif

    cycle
  endif

  if (ddz0 > 0 .and. ddz1 > 0) then
    if (kick1%ix_ele_source == csr%ix_ele_kick) return  ! Source ahead of kick pt => ignore.
    if (last_step == -1) exit      ! Round off error can cause problems
    last_step = 1
    kick1%ix_ele_source = kick1%ix_ele_source + 1

    if (csr%eleinfo(kick1%ix_ele_source)%ele%key == match$) then
      dr_match = 0
      kick1%ix_ele_source = kick1%ix_ele_source + 1
    endif

    cycle
  endif

  ! Only possibility left is that root is bracketed.

  s_source = super_zbrent (ddz_calc_csr, 0.0_rp, einfo_s%L_chord, 1e-12_rp, 1e-8_rp, status)
  return
    
enddo

call out_io (s_fatal$, r_name, &
    'CSR CALCULATION ERROR. PLEASE REPORT THIS...', &
    'WHILE TRACKING THROUGH ELEMENT: ', csr%kick_ele%name)
if (global_com%exit_on_error) call err_exit
err_flag = .true.

end function s_source_calc

!----------------------------------------------------------------------------
!----------------------------------------------------------------------------
!----------------------------------------------------------------------------
!+
! Function ddz_calc_csr (s_chord_source, status) result (ddz_this)
!
! Routine to calculate the distance between the source particle and the
! kicked particle at constant time minus the target distance.
! Made a module procedure (not nested) to avoid a stack trampoline. State is passed
! from s_source_calc via the csr_*_ptr / csr_dr_match module variables.
!
! Input:
!   s_chord_source  -- real(rp): Chord distance from start of element.
!
! Output:
!   ddz_this        -- real(rp): Distance between source and kick particles: Calculated - Wanted.
!-

function ddz_calc_csr (s_chord_source, status) result (ddz_this)

implicit none

type (csr_ele_info_struct), pointer :: ce
real(rp), intent(in) :: s_chord_source
real(rp) ddz_this, x, z, c, s, dtheta_L
real(rp) s0, s1, ds, theta_L, dL, dL_mid

integer status
integer i

character(*), parameter :: r_name = 'ddz_calc_csr'

!

x = spline1(csr_einfo_s_ptr%spline, s_chord_source)
c = cos(csr_einfo_s_ptr%theta_chord)
s = sin(csr_einfo_s_ptr%theta_chord)
csr_kick1_ptr%floor_s%r = [x*c + s_chord_source*s, csr_csr_ptr%y_source, -x*s + s_chord_source*c] + csr_einfo_s_ptr%floor0%r + csr_dr_match_ptr   ! Floor coordinates

csr_kick1_ptr%L_vec = csr_csr_ptr%floor_k%r - csr_kick1_ptr%floor_s%r
csr_kick1_ptr%L = sqrt(dot_product(csr_kick1_ptr%L_vec, csr_kick1_ptr%L_vec))
csr_kick1_ptr%theta_L = atan2(csr_kick1_ptr%L_vec(1), csr_kick1_ptr%L_vec(3))

s0 = s_chord_source
s1 = csr_csr_ptr%s_chord_kick

if (csr_kick1_ptr%ix_ele_source == csr_csr_ptr%ix_ele_kick) then
  ds = s1 - s0
  ! dtheta_L = angle of L line in centroid chord ref frame
  dtheta_L = csr_einfo_s_ptr%spline%coef(1) + csr_einfo_s_ptr%spline%coef(2) * (2*s0 + ds) + csr_einfo_s_ptr%spline%coef(3) * (3*s0**2 + 3*s0*ds + ds**2)
  dL = dspline_len(s0, s1, csr_einfo_s_ptr%spline, dtheta_L) ! = Ls - L
  ! Ls is negative if the source pt is ahead of the kick pt (ds < 0). But L is always positive.
  if (ds < 0) dL = dL + 2 * ds    ! Correct for L always being positive.
  csr_kick1_ptr%theta_sl = spline1(csr_einfo_s_ptr%spline, s0, 1) - dtheta_L
  csr_kick1_ptr%theta_lk = dtheta_L - spline1(csr_einfo_s_ptr%spline, s1, 1)

else
  ! In an element where the beam centroid takes a backstep, %theta_chord will be anti-parallel to
  ! other angles. This is why pi/2 is used with modulo2 to make sure angles are in the range [-pi/2, pi/2]
  theta_L = csr_kick1_ptr%theta_L
  dL = dspline_len(s0, csr_einfo_s_ptr%L_chord, csr_einfo_s_ptr%spline, modulo2(theta_L-csr_einfo_s_ptr%theta_chord, pi/2))
  if (csr_dl_interior_sum(csr_kick1_ptr%ix_ele_source+1, csr_csr_ptr%ix_ele_kick-1, theta_L, dL_mid)) then
    dL = dL + dL_mid
  else
    do i = csr_kick1_ptr%ix_ele_source+1, csr_csr_ptr%ix_ele_kick-1
      ce => csr_csr_ptr%eleinfo(i)
      if (ce%ele%key == match$) cycle  ! Match elements are adjusted to give zero displacement.
      dL = dL + dspline_len(0.0_rp, ce%L_chord, ce%spline, modulo2(theta_L-ce%theta_chord, pi/2))
    enddo
  endif
  ce => csr_csr_ptr%eleinfo(csr_csr_ptr%ix_ele_kick)
  dL = dL + dspline_len(0.0_rp, s1, ce%spline, modulo2(theta_L-ce%theta_chord, pi/2))
  csr_kick1_ptr%theta_sl = modulo2((spline1(csr_einfo_s_ptr%spline, s0, 1) + csr_einfo_s_ptr%theta_chord) - theta_L, pi/2)
  csr_kick1_ptr%theta_lk = modulo2(theta_L - (spline1(ce%spline, s1, 1) + ce%theta_chord), pi/2)
endif

csr_kick1_ptr%floor_s%theta = csr_kick1_ptr%theta_sl + csr_kick1_ptr%theta_L

! The above calc for dL neglected csr%y_source. So must correct for this.

if (csr_csr_ptr%y_source /= 0) dL = dL - (csr_kick1_ptr%L - sqrt(csr_kick1_ptr%L_vec(1)**2 + csr_kick1_ptr%L_vec(3)**2))
csr_kick1_ptr%dL = dL
ddz_this = csr_kick1_ptr%L / (2 * csr_csr_ptr%gamma2) + dL
ddz_this = ddz_this - csr_kick1_ptr%dz_particles

end function ddz_calc_csr

!----------------------------------------------------------------------------
!----------------------------------------------------------------------------
!----------------------------------------------------------------------------
!+
! Subroutine lsc_kick_params_calc (ele, csr)
!
! Routine to cache intermediate values needed for the lsc calculation.
! This routine is not for image currents.
!
! Input:
!   ele       -- Element_struct: Element to set up cache for.
!   csr       -- csr_struct: 
!     %slice(:)   -- bin array of particle averages.
!
! Output:
!   csr     -- csr_struct: Binned particle averages.
!     %slice(:)   -- bin array of particle averages.
!-

subroutine lsc_kick_params_calc (ele, csr)

use da2_mod

implicit none

type (ele_struct) ele
type (csr_struct), target :: csr

real(rp), pointer :: f(:,:)
real(rp) factor, f00, c_val, dz_half, z_center_i
real(rp) sx2, sy2, g_z1_s, g_z2_s, h_z1_s, h_z2_s, alph, bet, ss, f1(0:2,0:2)

integer i, j, n_bin

! Shared read-only arrays (source slice properties, independent of kick index i)
real(rp), allocatable :: sx_v(:), sy_v(:), a_v(:), b_v(:)
real(rp), allocatable :: charge_v(:), dcdz_v(:), z_center_v(:)
real(rp), allocatable :: radix_v(:), sr_v(:)

! Thread-private work arrays (recomputed each iteration of the i loop)
real(rp), allocatable :: abs_z_v(:), z1_v(:), z2_v(:), rho0_v(:), drho_v(:)
real(rp), allocatable :: b2cz1_v(:), b2cz2_v(:), abcz1_v(:), abcz2_v(:)
real(rp), allocatable :: atz1_v(:), atz2_v(:), bcd_v(:), dk0_v(:)
integer, allocatable :: sign_v(:)

character(*), parameter :: r_name = 'lsc_kick_params_calc'

!

if (ele%space_charge_method /= slice$) return

n_bin = space_charge_com%n_bin

factor = csr%kick_factor * csr%actual_track_step * classical_radius(csr%species) / &
                              (csr%rel_mass * e_charge * abs(charge_of(csr%species)) * csr%gamma)

c_val = csr%gamma**2
dz_half = csr%dz_slice / 2

! Precompute j-dependent arrays (source slice properties, independent of kick index i)
! These are shared read-only across threads.

allocate(sx_v(n_bin), sy_v(n_bin), a_v(n_bin), b_v(n_bin))
allocate(charge_v(n_bin), dcdz_v(n_bin), z_center_v(n_bin))
allocate(radix_v(n_bin), sr_v(n_bin))

do j = 1, n_bin
  sx_v(j) = csr%slice(j)%sig_x
  sy_v(j) = csr%slice(j)%sig_y
  charge_v(j) = csr%slice(j)%charge
  dcdz_v(j) = csr%slice(j)%dcharge_density_dz
  z_center_v(j) = csr%slice(j)%z_center
enddo

! Quantities that depend only on the source slice (j), not on kick slice (i)
a_v = sx_v * sy_v
b_v = csr%gamma * (sx_v**2 + sy_v**2) / (sx_v + sy_v)
radix_v = -b_v**2 + 4 * a_v * c_val
sr_v = sqrt(abs(radix_v))

! Compute the kick at the center of each bin (parallelized).
! i = index of slice where kick is computed.
! Each iteration writes only to csr%slice(i)%kick_lsc, so the outer loop is parallelizable.
! Thread-private work arrays are allocated once per thread (inside the parallel region, outside the do loop).

!$OMP parallel default(none) &
!$OMP   shared(n_bin, csr, z_center_v, charge_v, dcdz_v, a_v, b_v, radix_v, sr_v, c_val, dz_half, factor) &
!$OMP   private(i, j, z_center_i, abs_z_v, z1_v, z2_v, rho0_v, drho_v, bcd_v, abcz1_v, abcz2_v, &
!$OMP           b2cz1_v, b2cz2_v, atz1_v, atz2_v, dk0_v, sign_v)
allocate(abs_z_v(n_bin), z1_v(n_bin), z2_v(n_bin), rho0_v(n_bin), drho_v(n_bin))
allocate(b2cz1_v(n_bin), b2cz2_v(n_bin), abcz1_v(n_bin), abcz2_v(n_bin))
allocate(atz1_v(n_bin), atz2_v(n_bin), bcd_v(n_bin), dk0_v(n_bin))
allocate(sign_v(n_bin))

!$OMP do
do i = 1, n_bin
  z_center_i = csr%slice(i)%z_center
  abs_z_v = abs(z_center_i - z_center_v)
  do j = 1, n_bin
    if (z_center_i > z_center_v(j)) then
      sign_v(j) = 1
    elseif (z_center_i < z_center_v(j)) then
      sign_v(j) = -1
    else
      sign_v(j) = 0
    endif
  enddo
  z1_v = abs_z_v - dz_half
  z2_v = abs_z_v + dz_half
  drho_v = dcdz_v * sign_v
  rho0_v = charge_v / csr%dz_slice - drho_v * abs_z_v

  ! Self-slice override (diagonal: i == j)
  drho_v(i) = dcdz_v(i)
  rho0_v(i) = 0
  z1_v(i) = 0
  z2_v(i) = dz_half
  sign_v(i) = -2        ! Factor of 2 accounts for 1/2 we did not integrate over.

  bcd_v = 2 * c_val * rho0_v - b_v * drho_v
  abcz1_v = a_v + b_v * z1_v + c_val * z1_v**2
  abcz2_v = a_v + b_v * z2_v + c_val * z2_v**2
  b2cz1_v = b_v + 2 * c_val * z1_v
  b2cz2_v = b_v + 2 * c_val * z2_v
  atz1_v = atan(b2cz1_v / sr_v) / sr_v
  atz2_v = atan(b2cz2_v / sr_v) / sr_v
  do j = 1, n_bin
    if (radix_v(j) <= 0) then
      atz1_v(j) = log((b2cz1_v(j) - sr_v(j)) / (b2cz1_v(j) + sr_v(j))) / (2 * sr_v(j))
      atz2_v(j) = log((b2cz2_v(j) - sr_v(j)) / (b2cz2_v(j) + sr_v(j))) / (2 * sr_v(j))
    endif
  enddo
  dk0_v = factor * ((2 * atz2_v * bcd_v + drho_v * log(abcz2_v)) - &
                     (2 * atz1_v * bcd_v + drho_v * log(abcz1_v))) / (2 * c_val)
  csr%slice(i)%kick_lsc = csr%slice(i)%kick_lsc + sum(sign_v * dk0_v)
enddo
!$OMP end do
deallocate(abs_z_v, z1_v, z2_v, rho0_v, drho_v)
deallocate(b2cz1_v, b2cz2_v, abcz1_v, abcz2_v, atz1_v, atz2_v, bcd_v, dk0_v)
deallocate(sign_v)
!$OMP end parallel

! Transverse dependence DA2 coefficients.
! Each outer iteration i writes only to csr%slice(i)%coef_lsc_plus/minus, so i is parallelizable.
! The inner j loop has a serial dependency (harmonic-mean accumulation), but different i are independent.

if (space_charge_com%lsc_kick_transverse_dependence) then
  !$OMP parallel default(none) &
  !$OMP   shared(n_bin, csr, z_center_v, charge_v, dcdz_v, a_v, b_v, radix_v, sr_v, sx_v, sy_v, c_val, dz_half, factor) &
  !$OMP   private(i, j, z_center_i, abs_z_v, z1_v, z2_v, rho0_v, drho_v, bcd_v, abcz1_v, abcz2_v, &
  !$OMP           b2cz1_v, b2cz2_v, atz1_v, atz2_v, dk0_v, sign_v, &
  !$OMP           f, f1, f00, sx2, sy2, g_z1_s, g_z2_s, h_z1_s, h_z2_s, alph, bet, ss)
  allocate(abs_z_v(n_bin), z1_v(n_bin), z2_v(n_bin), rho0_v(n_bin), drho_v(n_bin))
  allocate(b2cz1_v(n_bin), b2cz2_v(n_bin), abcz1_v(n_bin), abcz2_v(n_bin))
  allocate(atz1_v(n_bin), atz2_v(n_bin), bcd_v(n_bin), dk0_v(n_bin))
  allocate(sign_v(n_bin))

  !$OMP do
  do i = 1, n_bin
    z_center_i = csr%slice(i)%z_center

    abs_z_v = abs(z_center_i - z_center_v)

    do j = 1, n_bin
      if (z_center_i > z_center_v(j)) then
        sign_v(j) = 1
      elseif (z_center_i < z_center_v(j)) then
        sign_v(j) = -1
      else
        sign_v(j) = 0
      endif
    enddo

    z1_v = abs_z_v - dz_half
    z2_v = abs_z_v + dz_half
    drho_v = dcdz_v * sign_v
    rho0_v = charge_v / csr%dz_slice - drho_v * abs_z_v

    drho_v(i) = dcdz_v(i)
    rho0_v(i) = 0
    z1_v(i) = 0
    z2_v(i) = dz_half
    sign_v(i) = -2

    bcd_v = 2 * c_val * rho0_v - b_v * drho_v
    abcz1_v = a_v + b_v * z1_v + c_val * z1_v**2
    abcz2_v = a_v + b_v * z2_v + c_val * z2_v**2
    b2cz1_v = b_v + 2 * c_val * z1_v
    b2cz2_v = b_v + 2 * c_val * z2_v

    atz1_v = atan(b2cz1_v / sr_v) / sr_v
    atz2_v = atan(b2cz2_v / sr_v) / sr_v

    do j = 1, n_bin
      if (radix_v(j) <= 0) then
        atz1_v(j) = log((b2cz1_v(j) - sr_v(j)) / (b2cz1_v(j) + sr_v(j))) / (2 * sr_v(j))
        atz2_v(j) = log((b2cz2_v(j) - sr_v(j)) / (b2cz2_v(j) + sr_v(j))) / (2 * sr_v(j))
      endif
    enddo

    dk0_v = factor * ((2 * atz2_v * bcd_v + drho_v * log(abcz2_v)) - &
                       (2 * atz1_v * bcd_v + drho_v * log(abcz1_v))) / (2 * c_val)

    do j = 1, n_bin
      if (dk0_v(j) == 0) cycle

      f00 = 1 / dk0_v(j)
      sx2 = sx_v(j)**2
      sy2 = sy_v(j)**2

      g_z1_s = a_v(j) * (b2cz1_v(j)*bcd_v(j) + 4*abcz1_v(j)*atz1_v(j)*bcd_v(j)*c_val - drho_v(j)*radix_v(j)) / &
               (2*abcz1_v(j)*c_val*radix_v(j))
      g_z2_s = a_v(j) * (b2cz2_v(j)*bcd_v(j) + 4*abcz2_v(j)*atz2_v(j)*bcd_v(j)*c_val - drho_v(j)*radix_v(j)) / &
               (2*abcz2_v(j)*c_val*radix_v(j))
      h_z1_s = (b_v(j)*b_v(j)*b2cz1_v(j)*bcd_v(j) - 6*a_v(j)*b2cz1_v(j)*bcd_v(j)*c_val - &
                4*abcz1_v(j)*b2cz1_v(j)*bcd_v(j)*c_val - 24*abcz1_v(j)**2*atz1_v(j)*bcd_v(j)*c_val**2 + &
                drho_v(j)*radix_v(j)**2 - 2*b_v(j)*b2cz1_v(j)*bcd_v(j)*c_val*z1_v(j) - &
                2*b2cz1_v(j)*bcd_v(j)*(c_val*z1_v(j))**2)
      h_z2_s = (b_v(j)*b_v(j)*b2cz2_v(j)*bcd_v(j) - 6*a_v(j)*b2cz2_v(j)*bcd_v(j)*c_val - &
                4*abcz2_v(j)*b2cz2_v(j)*bcd_v(j)*c_val - 24*abcz2_v(j)**2*atz2_v(j)*bcd_v(j)*c_val**2 + &
                drho_v(j)*radix_v(j)**2 - 2*b_v(j)*b2cz2_v(j)*bcd_v(j)*c_val*z2_v(j) - &
                2*b2cz2_v(j)*bcd_v(j)*(c_val*z2_v(j))**2)

      alph = f00**2 * (g_z2_s - g_z1_s)
      bet = f00**3 * (g_z2_s - g_z1_s)**2 + (f00 * a_v(j))**2 * &
            (h_z2_s/abcz2_v(j)**2 - h_z1_s/abcz1_v(j)**2) / (4 * c_val * radix_v(j)**2)

      ss = 1.0_rp / sign_v(j)
      f1(0,0) = ss * f00
      f1(0,1) = ss * alph / (2 * sy2)
      f1(0,2) = ss * (alph + 2*bet) / (8 * sy2**2)
      f1(1,0) = ss * alph / (2 * sx2)
      f1(1,1) = ss * (alph + 2*bet) / (4 * sx2 * sy2)
      f1(2,0) = ss * (alph + 2*bet) / (8 * sx2**2)

      if (f1(0,0) > 0) then
        f => csr%slice(i)%coef_lsc_plus
      else
        f => csr%slice(i)%coef_lsc_minus
      endif

      if (f(0,0) == 0) then  ! If first time
        f = f1
      else
        f = da2_div(da2_mult(f1, f), f + f1)
      endif
    enddo

  enddo
  !$OMP end do
  deallocate(abs_z_v, z1_v, z2_v, rho0_v, drho_v)
  deallocate(b2cz1_v, b2cz2_v, abcz1_v, abcz2_v, atz1_v, atz2_v, bcd_v, dk0_v)
  deallocate(sign_v)
  !$OMP end parallel
endif

deallocate(sx_v, sy_v, a_v, b_v, charge_v, dcdz_v, z_center_v)
deallocate(radix_v, sr_v)

end subroutine lsc_kick_params_calc

!----------------------------------------------------------------------------
!----------------------------------------------------------------------------
!----------------------------------------------------------------------------
!+
! Subroutine I_csr (kick1, i_bin, csr) 
!
! Routine to calculate the CSR kick integral (at y = 0)
!
! Input:
!   kick1      -- csr_kick1_struct: 
!   i_bin      -- integer: Bin index.
!   csr    -- csr_struct:
!
! Output:
!   kick1     -- csr_kick1_struct: 
!     %I_csr     -- real(rp): CSR kick integral.
!     %I_int_csr -- real(rp): Integral of I_csr. Only calculated for i_bin = 1 since it is not needed otherwise.
!-

subroutine I_csr (kick1, i_bin, csr)

implicit none

type (csr_kick1_struct), target :: kick1
type (csr_struct), target :: csr
type (csr_kick1_struct), pointer :: k
type (csr_ele_info_struct), pointer :: eleinfo
type (spline_struct), pointer :: spl

real(rp) g_bend, z, zz, Ls, L, dtheta_L, dL, s_chord_kick
integer i_bin, ix_ele_kick

!

kick1%I_int_csr = 0
kick1%I_csr = 0

! No kick when source particle is ahead of the kicked particle

z = kick1%dz_particles
if (z <= 0) return

!

k => kick1
k%I_csr = -csr%kick_factor * 2 * (k%dL / z + csr%gamma2 * k%theta_sl * k%theta_lk / (1 + csr%gamma2 * k%theta_sl**2)) / k%L

! I_csr Integral 

if (i_bin == 1) then
  ix_ele_kick = csr%ix_ele_kick
  s_chord_kick = csr%s_chord_kick
  do
    if (s_chord_kick /= 0) exit  ! Not at edge of element and element has finite length
    ix_ele_kick = ix_ele_kick - 1
    if (ix_ele_kick == 0) return  ! No kick from before beginning of lattice
    s_chord_kick = csr%eleinfo(ix_ele_kick)%L_chord
  enddo

  spl => csr%eleinfo(ix_ele_kick)%spline
  g_bend = -spline1(spl, s_chord_kick, 2) / sqrt(1 + spline1(spl, s_chord_kick, 1)**2)**3

  if (k%ix_ele_source == ix_ele_kick) then
    Ls = k%L + k%dL
    k%I_int_csr = -csr%kick_factor * ((g_bend * Ls/2)**2 - log(2 * csr%gamma2 * z / Ls) / csr%gamma2)  
  else
    ! Since source pt is in another element, split integral into pieces.
    ! First integrate over element containing the kick point.
    L = s_chord_kick
    eleinfo => csr%eleinfo(ix_ele_kick)
    dtheta_L = eleinfo%spline%coef(1) + eleinfo%spline%coef(2) * L + eleinfo%spline%coef(3) * L**2
    dL = dspline_len(0.0_rp, L, eleinfo%spline, dtheta_L) ! = Ls - L
    Ls = L + dL
    zz = L / (2 * csr%gamma2) + dL
    k%I_int_csr = -csr%kick_factor * ((g_bend * Ls/2)**2 - log(2 * csr%gamma2 * zz / Ls) / csr%gamma2)
    ! Now add on rest of integral
    k%I_int_csr = k%I_int_csr + k%I_csr * (z - zz)
  endif

else
  kick1%I_int_csr = (kick1%I_csr + csr%kick1(i_bin-1)%I_csr) * csr%dz_slice / 2
endif

end subroutine I_csr

!----------------------------------------------------------------------------
!----------------------------------------------------------------------------
!----------------------------------------------------------------------------
!+
! Subroutine image_charge_kick_calc (kick1, csr) 
!
! Routine to calculate the image charge kick.
!
! Input:
!   kick1    -- csr_kick1_struct: 
!   csr      -- csr_struct:
!
! Output:
!   kick1             -- csr_kick1_struct: 
!     %image_kick_csr -- real(rp): Image charge kick.
!-

subroutine image_charge_kick_calc (kick1, csr)

implicit none

type (csr_kick1_struct), target :: kick1
type (csr_struct), target :: csr
type (csr_kick1_struct), pointer :: k
type (spline_struct), pointer :: sp

real(rp) N_vec(3), G_vec(3), B_vec(3), Bp_vec(3), NBp_vec(3), NBpG_vec(3), rad_cross_vec(3)
real(rp) z, sin_phi, cos_phi, OneNBp, OneNBp3, radiate, coulomb1, theta, g_bend

!

k => kick1
sp => csr%eleinfo(k%ix_ele_source)%spline

g_bend = -spline1(sp, k%s_chord_source, 2) / sqrt(1 + spline1(sp, k%s_chord_source, 1)**2)**3
theta = k%floor_s%theta

Bp_vec = csr%beta * [sin(theta), 0.0_rp, cos(theta) ]             ! beta vector at source point
G_vec = csr%beta**2 * g_bend * [-cos(theta), 0.0_rp, sin(theta) ] ! Acceleration vector

k%image_kick_csr = 0
z = k%dz_particles

N_vec = (csr%floor_k%r - k%floor_s%r) / k%L

theta = csr%floor_k%theta
B_vec = [sin(theta), 0.0_rp, cos(theta)]        ! Beta vector at kicked point


OneNBp = 1 - sum(N_vec * Bp_vec)
OneNBp3 = OneNBp**3

NBp_vec = N_vec - Bp_vec
NBpG_vec = cross_product(NBp_vec, G_vec)
rad_cross_vec = cross_product(N_vec, NBpG_vec)

radiate  = dot_product (B_vec, rad_cross_vec) / (k%L * OneNBp3)
coulomb1 = dot_product (B_vec, NBp_vec) / (csr%gamma2 * k%L**2 * OneNBp3)
kick1%image_kick_csr = csr%kick_factor * (radiate + coulomb1)

end subroutine image_charge_kick_calc

!----------------------------------------------------------------------------
!----------------------------------------------------------------------------
!----------------------------------------------------------------------------
!+
! Subroutine csr_and_sc_apply_kicks_view (ele, csr, v)
!
! Routine to calculate the longitudinal coherent synchrotron radiation kick.
!
! Input:
!   ele         -- ele_struct: Element being tracked through.
!   csr         -- csr_struct: 
!   v           -- csr_particle_view_struct: View of the particles to kick (csr_view_particles or csr_view_soa).
!
! Output:
!   v           -- csr_particle_view_struct: Particles with kick applied.
!-

subroutine csr_and_sc_apply_kicks_view (ele, csr, v)

use da2_mod

implicit none

type (ele_struct) ele
type (csr_struct), target :: csr
type (csr_particle_view_struct) v
type (csr_bunch_slice_struct), pointer :: slice

real(rp) zp, r1, r0, dz, dpz, nk(2), dnk(2,2), f0, f, beta0, dpx, dpy, x, y, f_tot
real(rp) Evec(3), factor, pz0, dct_ave, new_beta, ef
real(rp), allocatable :: kicks(:)
integer i, n, i0, i_del, ip
logical done

! CSR kick and Slice space charge kick
! We use a weighted average so that the integral varies smoothly as a function of particle%vec(5).

if (ele%csr_method == one_dim$ .or. ele%space_charge_method == slice$) then

  ! CSR-only kick (no space charge): each particle reads shared slice data and updates only its own vec(6).
  if (ele%csr_method == one_dim$ .and. ele%space_charge_method /= slice$) then
    done = .false.
    if (bunch_device_resident()) then
      allocate (kicks(space_charge_com%n_bin))
      kicks = csr%slice(1:space_charge_com%n_bin)%kick_csr
      call bunch_device_csr_kick (csr_soa, space_charge_com%n_bin, kicks, csr%slice(1)%z_center, csr%dz_slice, done)
    endif
    if (.not. done) then
    !$OMP parallel do default(none) shared(v, csr, space_charge_com, global_com) private(ip, zp, i0, r1, r0, beta0)
    do ip = 1, size(v%z)
      if (v%state(ip) /= alive$) cycle
      zp = v%z(ip)
      i0 = int((zp - csr%slice(1)%z_center) / csr%dz_slice) + 1
      r1 = (zp - csr%slice(i0)%z_center) / csr%dz_slice
      r0 = 1 - r1
      if (r1 < -0.01_rp .or. r1 > 1.01_rp .or. i0 < 1 .or. i0 >= space_charge_com%n_bin) then
        call out_io (s_error$, 'csr_and_sc_apply_kicks_view', 'CSR INTERNAL ERROR!')
        if (global_com%exit_on_error) call err_exit
      endif
      v%pz(ip) = v%pz(ip) + r0 * csr%slice(i0)%kick_csr + r1 * csr%slice(i0+1)%kick_csr
      ! Must update beta and z due to the energy change
      beta0 = v%beta(ip)
      call convert_pc_to ((1 + v%pz(ip)) * v%p0c(ip), v%species(ip), beta = v%beta(ip))
      v%z(ip) = v%z(ip) * v%beta(ip) / beta0
    enddo
    !$OMP end parallel do
    endif

  else
  ! General case with possible space charge
  !$OMP parallel do default(none) &
  !$OMP   shared(v, csr, ele, space_charge_com, global_com) &
  !$OMP   private(ip, slice, zp, i0, r1, r0, dpz, x, y, beta0, f0, f, dpx, dpy, nk, dnk)
  do ip = 1, size(v%z)
    if (v%state(ip) /= alive$) cycle
    zp = v%z(ip)
    i0 = int((zp - csr%slice(1)%z_center) / csr%dz_slice) + 1
    r1 = (zp - csr%slice(i0)%z_center) / csr%dz_slice
    r0 = 1 - r1

    ! r1 should be in [0,1] but allow for some round-off error
    if (r1 < -0.01_rp .or. r1 > 1.01_rp .or. i0 < 1 .or. i0 >= space_charge_com%n_bin) then
      call out_io (s_error$, 'csr_and_sc_apply_kicks_view', 'CSR INTERNAL ERROR!')
      if (global_com%exit_on_error) call err_exit
    endif

    ! CSR kick
    ! We use a weighted average so that the integral varies smoothly as a function of particle%vec(5).

    if (ele%csr_method == one_dim$) then
      v%pz(ip) = v%pz(ip) + r0 * csr%slice(i0)%kick_csr + r1 * csr%slice(i0+1)%kick_csr
    endif

  ! Slice space charge kick

  if (ele%space_charge_method == slice$) then
    if (space_charge_com%lsc_kick_transverse_dependence) then
      x = v%x(ip)
      y = v%y(ip)
      dpz = 0

      slice => csr%slice(i0)
      if (slice%coef_lsc_plus(0,0) /= 0)  dpz = dpz + r0 / da2_evaluate(slice%coef_lsc_plus, (x-csr%x0_bunch)**2, (y-csr%y0_bunch)**2)
      if (slice%coef_lsc_minus(0,0) /= 0) dpz = dpz + r0 / da2_evaluate(slice%coef_lsc_minus, (x-csr%x0_bunch)**2, (y-csr%y0_bunch)**2)

      slice => csr%slice(i0+1)
      if (slice%coef_lsc_plus(0,0) /= 0)  dpz = dpz + r1 / da2_evaluate(slice%coef_lsc_plus, (x-csr%x0_bunch)**2, (y-csr%y0_bunch)**2)
      if (slice%coef_lsc_minus(0,0) /= 0) dpz = dpz + r1 / da2_evaluate(slice%coef_lsc_minus, (x-csr%x0_bunch)**2, (y-csr%y0_bunch)**2)

      v%pz(ip) = v%pz(ip) + dpz

    else
      v%pz(ip) = v%pz(ip) + r0 * csr%slice(i0)%kick_lsc + r1 * csr%slice(i0+1)%kick_lsc
    endif

    ! Transverse space charge. Like the beam-beam interaction but in this case the particles are going
    ! in the same direction longitudinally. In this case, the kicks due to the electric and magnetic fields
    ! tend to cancel instead of add as in the bbi case.

    f0 = csr%kick_factor * csr%actual_track_step * classical_radius(csr%species) / (twopi * &
             csr%dz_slice * csr%rel_mass * e_charge * abs(charge_of(v%species(ip))) * (1 + v%pz(ip)) * csr%gamma**3)

    dpx = 0;  dpy = 0

    ! Interpolate between slices. If one of the slices does not have 

    slice => csr%slice(i0)
    call bbi_kick (v%x(ip)-slice%x0, v%y(ip)-slice%y0, [slice%sig_x, slice%sig_y], nk, dnk)
    f = f0 * r0 * slice%charge / (slice%sig_x + slice%sig_y)
    ! The kick is negative of the bbi kick. That is, the kick is outward.
    dpx = -nk(1) * f
    dpy = -nk(2) * f

    slice => csr%slice(i0+1)
    call bbi_kick (v%x(ip)-slice%x0, v%y(ip)-slice%y0, [slice%sig_x, slice%sig_y], nk, dnk)
    f = f0 * r1 * slice%charge / (slice%sig_x + slice%sig_y)
    ! The kick is negative of the bbi kick. That is, the kick is outward.
    dpx = dpx - nk(1) * f   
    dpy = dpy - nk(2) * f

    if (slice%sig_x == 0 .or. slice%sig_y == 0) call err_exit

    ! 1/2 of the kick is electric and this leads to an energy change.
    ! The formula for v%pz(ip) assumes that dpx and dpy are small so only the linear terms are kept.

    v%px(ip) = v%px(ip) + dpx
    v%py(ip) = v%py(ip) + dpy
    v%pz(ip) = v%pz(ip) + 0.5_rp * (dpx*v%px(ip) + dpy*v%py(ip))

    ! Must update beta and z due to the energy change (CSR, longitudinal and transverse space charge kicks).

    beta0 = v%beta(ip)
    call convert_pc_to ((1+v%pz(ip))* v%p0c(ip), v%species(ip), beta = v%beta(ip))
    v%z(ip) = v%z(ip) * v%beta(ip) / beta0
  endif


  enddo
  !$OMP end parallel do
  endif  ! end of general case (else branch)
endif

! Mesh Space charge kick

if (ele%space_charge_method == fft_3d$) then
  call apply_fft_3d_kicks(csr, v)
endif

end subroutine csr_and_sc_apply_kicks_view

!----------------------------------------------------------------------------
!----------------------------------------------------------------------------
!----------------------------------------------------------------------------
!+
! Subroutine apply_fft_3d_kicks (csr, v)
!
! Routine to apply FFT-based 3D space charge kicks to particles.
! Deposits charge on a mesh, solves for the field, interpolates back, and applies kicks.
!
! Input:
!   csr         -- csr_struct: Contains mesh, position arrays, and tracking parameters.
!   v           -- csr_particle_view_struct: Particles to kick.
!
! Output:
!   v           -- csr_particle_view_struct: Particles with kicks applied.
!-

subroutine apply_fft_3d_kicks (csr, v)

!$ use omp_lib, only: omp_in_parallel
implicit none

type (csr_struct), target :: csr
type (csr_particle_view_struct) v

! Alive-particle data packed contiguously. Kept between calls (grow only) since this runs every
! tracking step and the arrays are as large as the bunch. The saved arrays are shared, so when called
! from within a parallel region (bunches tracked concurrently) per-call arrays are used instead.
real(rp), allocatable, save :: x_pk(:), y_pk(:), z_pk(:), q_pk(:), beta_pk(:), E_batch(:,:)
integer, allocatable, save :: idx_pk(:)
real(rp), allocatable :: x_l(:), y_l(:), z_l(:), q_l(:), beta_l(:), E_l(:,:)
integer, allocatable :: idx_l(:)
integer :: n
logical :: nested, done

!

if (bunch_device_resident()) then
  call bunch_device_sc_kick_resident (csr%mesh3d, csr%actual_track_step, space_charge_com%mesh_growth_factor, &
                                      space_charge_com%mesh_shrink_factor, csr_soa, done)
  if (done) return
endif

if (bunch_device_on()) then
  call bunch_device_sc_kick (csr%mesh3d, csr%actual_track_step, space_charge_com%mesh_growth_factor, &
                             space_charge_com%mesh_shrink_factor, v%x, v%y, v%z, v%px, v%py, v%pz, v%p0c, v%beta, &
                             v%charge, v%species, v%state, done)
  if (done) return
endif

n = size(v%z)
nested = .false.
!$ nested = omp_in_parallel()

if (nested) then
  allocate(x_l(n), y_l(n), z_l(n), q_l(n), beta_l(n), E_l(3,n), idx_l(n))
  call kick_particles (x_l, y_l, z_l, q_l, beta_l, E_l, idx_l)
  return
endif

if (allocated(x_pk)) then
  if (size(x_pk) < n) deallocate(x_pk, y_pk, z_pk, q_pk, beta_pk, E_batch, idx_pk)
endif
if (.not. allocated(x_pk)) allocate(x_pk(n), y_pk(n), z_pk(n), q_pk(n), beta_pk(n), E_batch(3,n), idx_pk(n))

call kick_particles (x_pk, y_pk, z_pk, q_pk, beta_pk, E_batch, idx_pk)

!------------------------------------------------------------------------
contains

subroutine kick_particles (x_pk, y_pk, z_pk, q_pk, beta_pk, E_batch, idx_pk)

real(rp) :: x_pk(:), y_pk(:), z_pk(:), q_pk(:), beta_pk(:), E_batch(:,:)
integer :: idx_pk(:)
real(rp) :: dct_ave, factor, pz0, ef, dpz, new_beta
real(rp), allocatable :: part(:)
integer :: i, n, n_interp, nb, ib

call pack_alive_particles (v, x_pk, y_pk, z_pk, q_pk, beta_pk, idx_pk, n_interp)
if (n_interp == 0) return

! Do the calculation with respect to the average of (time - time_ref) so that adding a constant time offset
! will not affect the calculation. Summed in fixed blocks in particle order so the result does not depend
! on the number of threads (and is a plain serial sum for at most 4096 particles).

nb = (n_interp + 4095) / 4096
allocate (part(nb))
!$OMP PARALLEL DO PRIVATE(n) IF (nb > 1)
do ib = 1, nb
  part(ib) = 0
  do n = (ib-1)*4096+1, min(ib*4096, n_interp)
    part(ib) = part(ib) + z_pk(n) / beta_pk(n)
  enddo
enddo
!$OMP END PARALLEL DO
dct_ave = 0
do ib = 1, nb
  dct_ave = dct_ave + part(ib)
enddo
dct_ave = dct_ave / n_interp

!$OMP PARALLEL DO IF (n_interp > 10000)
do n = 1, n_interp
  z_pk(n) = z_pk(n) - dct_ave * beta_pk(n)
enddo
!$OMP END PARALLEL DO

call deposit_particles (x_pk(1:n_interp), y_pk(1:n_interp), z_pk(1:n_interp), csr%mesh3d, qa=q_pk(1:n_interp), &
  mesh_growth_factor=space_charge_com%mesh_growth_factor, mesh_shrink_factor=space_charge_com%mesh_shrink_factor)
call space_charge_3d(csr%mesh3d)

! Batch interpolation and kick application
if (n_interp > 0) then
  call interpolate_field_batch(x_pk, y_pk, z_pk, csr%mesh3d, n_interp, E=E_batch)

  !$OMP PARALLEL DO PRIVATE(n, i, factor, pz0, ef, dpz, new_beta)
  do n = 1, n_interp
    i = idx_pk(n)
    factor = csr%actual_track_step / (v%p0c(i) * v%beta(i))
    pz0 = sqrt((1.0_rp + v%pz(i))**2 - v%px(i)**2 - v%py(i)**2)
    ! Considering magnetic field also, effectively reduces this force by 1/gamma^2
    v%px(i) = v%px(i) + E_batch(1,n) * factor / csr%mesh3d%gamma**2
    v%py(i) = v%py(i) + E_batch(2,n) * factor / csr%mesh3d%gamma**2
    ef = E_batch(3,n) * factor
    dpz = sqrt_alpha(1 + v%pz(i), ef*ef + 2 * ef * pz0)
    v%pz(i) = v%pz(i) + dpz
    call convert_pc_to (v%p0c(i) * (1 + v%pz(i)), v%species(i), beta = new_beta)
    v%z(i) = v%z(i) * new_beta / v%beta(i)
    v%beta(i) = new_beta
  enddo
  !$OMP END PARALLEL DO
endif

end subroutine kick_particles

end subroutine apply_fft_3d_kicks

!----------------------------------------------------------------------------
!----------------------------------------------------------------------------
!----------------------------------------------------------------------------
!+
! Subroutine pack_alive_particles (v, x, y, z, q, beta, idx, n_alive)
!
! Routine to copy the coordinates of the live particles into contiguous arrays, in particle order.
! Large bunches are packed in parallel: each thread counts the live particles in its block, the
! counts give each block's offset, then each thread fills its part.
!
! Input:
!   v             -- csr_particle_view_struct: Particles.
!   x(:), ...     -- real(rp): Arrays at least as large as the number of particles.
!
! Output:
!   x(:), y(:), z(:)  -- real(rp): x, y, z of the live particles in elements 1:n_alive.
!   q(:), beta(:)     -- real(rp): charge and beta.
!   idx(:)            -- integer: Particle index of each packed particle.
!   n_alive           -- integer: Number of live particles.
!-

subroutine pack_alive_particles (v, x, y, z, q, beta, idx, n_alive)

!$ use omp_lib
implicit none

type (csr_particle_view_struct) v
real(rp) x(:), y(:), z(:), q(:), beta(:)
integer idx(:), n_alive
integer, allocatable :: n_block(:)
integer i, k, it, nt, lo, hi, n_tot

!

n_tot = size(v%z)
nt = 1
!$ nt = omp_get_max_threads()
allocate (n_block(0:nt))
n_block = 0

!$OMP PARALLEL PRIVATE(it, lo, hi, i, k) SHARED(nt, n_block) IF (n_tot > 10000)
!$OMP SINGLE
nt = 1
!$ nt = omp_get_num_threads()
!$OMP END SINGLE

it = 0
!$ it = omp_get_thread_num()
lo = int(int(it, 8) * n_tot / nt) + 1
hi = int(int(it + 1, 8) * n_tot / nt)

do i = lo, hi
  if (v%state(i) == alive$) n_block(it+1) = n_block(it+1) + 1
enddo

!$OMP BARRIER
!$OMP SINGLE
do i = 1, nt
  n_block(i) = n_block(i) + n_block(i-1)
enddo
!$OMP END SINGLE

k = n_block(it)
do i = lo, hi
  if (v%state(i) /= alive$) cycle
  k = k + 1
  x(k) = v%x(i)
  y(k) = v%y(i)
  z(k) = v%z(i)
  q(k) = v%charge(i)
  beta(k) = v%beta(i)
  idx(k) = i
enddo
!$OMP END PARALLEL

n_alive = n_block(nt)

end subroutine pack_alive_particles

!----------------------------------------------------------------------------
!----------------------------------------------------------------------------
!----------------------------------------------------------------------------
!+
! Subroutine csr_dl_extend (eleinfo, i_from, i_to)
!
! Routine to fill entries i_from through i_to of the tables used by csr_dl_interior_sum.
! Entries before i_from must already be set.
!
! For a whole element with reference-line offset delta, dspline_len(0, L, spline, delta) is
! quadratic in u = c1 - delta (c = spline%coef):
!   dlen = (L/2) u^2 + P u + K,   P = L^2 c2 + L^3 c3,   K = (L/2) (4/3 L^2 c2^2 + 3 L^3 c2 c3 + 9 L^4 c3^2)
! ddz_calc_csr uses delta = modulo2(theta_L - theta_chord, pi/2). With theta_u the chord angle unwrapped
! modulo pi and theta_L' the matching branch of theta_L, delta = theta_L' - theta_u when no wrap
! occurs, so u = c1 + e + x with e = theta_u - theta_b and x = theta_b - theta_L' for any anchor
! angle theta_b. Expanding in x, a sum over elements needs only six moments:
!   sum(dlen) = m1 + m2 + x m3 + m4 + 2 x m5 + x^2 m6
!   m1 = sum((L/2) c1^2 + P c1 + K),  m2 = sum(B e),  m3 = sum(B),  m4 = sum(C e^2),  m5 = sum(C e),  m6 = sum(C)
!   B = L c1 + P,  C = L/2
! Moments are accumulated within blocks anchored at the block's first element so that the
! terms stay small (a single global prefix sum would lose precision to cancellation).
! Match elements contribute nothing, as in ddz_calc_csr.
!
! Input:
!   eleinfo(0:)  -- csr_ele_info_struct: Element info with chords and splines set through i_to.
!                     The tables are sized to match.
!   i_from, i_to -- integer: Range of entries to fill.
!-

subroutine csr_dl_extend (eleinfo, i_from, i_to)

implicit none

type (csr_ele_info_struct), target :: eleinfo(0:)
type (csr_ele_info_struct), pointer :: ei

real(rp) c(0:3), L, P, K, B, C2, e
integer i_from, i_to, i, i0, n, ib, n_blk

!

n = ubound(eleinfo, 1)
n_blk = n / csr_dl_block
i0 = i_from

! Growing the tables is rare (the eleinfo cache grows geometrically) so just refill from the start.

if (allocated(csr_dl_theta)) then
  if (ubound(csr_dl_theta, 1) < n) then
    deallocate (csr_dl_theta, csr_dl_mom, csr_dl_blk_min, csr_dl_blk_max)
    i0 = 0
  endif
endif

if (.not. allocated(csr_dl_theta)) then
  allocate (csr_dl_theta(0:n), csr_dl_mom(6,0:n), csr_dl_blk_min(0:n_blk), csr_dl_blk_max(0:n_blk))
  i0 = 0
endif

do i = i0, i_to
  ei => eleinfo(i)
  ib = i / csr_dl_block

  if (i == 0) then
    csr_dl_theta(i) = ei%theta_chord
  else
    csr_dl_theta(i) = csr_dl_theta(i-1) + modulo2(ei%theta_chord - csr_dl_theta(i-1), pi/2)
  endif

  if (modulo(i, csr_dl_block) == 0) then
    csr_dl_mom(:,i) = 0
    csr_dl_blk_min(ib) = csr_dl_theta(i)
    csr_dl_blk_max(ib) = csr_dl_theta(i)
  else
    csr_dl_mom(:,i) = csr_dl_mom(:,i-1)
    csr_dl_blk_min(ib) = min(csr_dl_blk_min(ib), csr_dl_theta(i))
    csr_dl_blk_max(ib) = max(csr_dl_blk_max(ib), csr_dl_theta(i))
  endif

  if (ei%ele%key == match$) cycle

  c = ei%spline%coef
  L = ei%L_chord
  P = L**2 * c(2) + L**3 * c(3)
  K = (L/2) * (4 * L**2 * c(2)**2 / 3 + 3 * L**3 * c(2) * c(3) + 9 * L**4 * c(3)**2)
  B = L * c(1) + P
  C2 = L / 2
  e = csr_dl_theta(i) - csr_dl_theta(ib * csr_dl_block)

  csr_dl_mom(:,i) = csr_dl_mom(:,i) + [C2 * c(1)**2 + P * c(1) + K, B * e, B, C2 * e**2, C2 * e, C2]
enddo

end subroutine csr_dl_extend

!----------------------------------------------------------------------------
!----------------------------------------------------------------------------
!----------------------------------------------------------------------------
!+
! Function csr_dl_interior_sum (i0, i1, theta_L, dl_sum) result (ok)
!
! Routine to sum dspline_len(0, L_chord, spline, modulo2(theta_L - theta_chord, pi/2)) over
! elements i0 through i1 (skipping match elements) using the tables from csr_dl_extend.
! Cost is proportional to the number of blocks spanned rather than the number of elements.
!
! Input:
!   i0, i1    -- integer: Element index range. An empty range gives dl_sum = 0.
!   theta_L   -- real(rp): Angle of the source to kick line.
!
! Output:
!   dl_sum    -- real(rp): Sum.
!   ok        -- logical: False if the tables do not apply (some element in the range has
!                  theta_L - theta_chord on the modulo2 branch cut). dl_sum is then not set.
!-

function csr_dl_interior_sum (i0, i1, theta_L, dl_sum) result (ok)

implicit none

integer i0, i1
real(rp) theta_L, dl_sum
logical ok

real(rp) m(6), thl, x, lim
integer j, j0, jb0, jb1, ib

!

ok = .false.
if (i1 < i0) then
  dl_sum = 0
  ok = .true.
  return
endif
if (.not. allocated(csr_dl_theta)) return
if (i0 < 0 .or. i1 > ubound(csr_dl_theta, 1)) return

! Small margin keeps away from the branch cut where modulo2 could round differently.
lim = pi/2 - 1e-9_rp
thl = csr_dl_theta(i1) + modulo2(theta_L - csr_dl_theta(i1), pi/2)
dl_sum = 0
j0 = i0

do while (j0 <= i1)
  ib = j0 / csr_dl_block
  jb0 = ib * csr_dl_block
  jb1 = min(jb0 + csr_dl_block - 1, i1)

  if (j0 == jb0 .and. jb1 == jb0 + csr_dl_block - 1) then
    if (csr_dl_blk_min(ib) - thl <= -lim .or. csr_dl_blk_max(ib) - thl >= lim) return
  else
    do j = j0, jb1
      if (abs(csr_dl_theta(j) - thl) >= lim) return
    enddo
  endif

  m = csr_dl_mom(:,jb1)
  if (j0 > jb0) m = m - csr_dl_mom(:,j0-1)
  x = csr_dl_theta(jb0) - thl
  dl_sum = dl_sum + m(1) + m(2) + x * m(3) + m(4) + 2 * x * m(5) + x**2 * m(6)

  j0 = jb1 + 1
enddo

ok = .true.

end function csr_dl_interior_sum

!----------------------------------------------------------------------------
!----------------------------------------------------------------------------
!----------------------------------------------------------------------------
!+
! Function dspline_len (s_chord0, s_chord1, spline, dtheta_ref) result (dlen)
!
! Routine to calculate the difference in length between the spline curve length and a referece line.
! Referece line is centroid chord (referece system of the spline) rotated by dtheta_ref.
!
! Input:
!   s_chord0    -- real(rp): Start position along centroid chord.
!   s_chord1    -- real(rp): Stop position along central_chord.
!   spline      -- spline_struct: Spline of x-position as a function of s.
!   dtheta_ref  -- real(rp), optional: angle to rotate the reference line from the centroid chord.
!                    Default is 0.
!
! Output:
!   dlen -- real(rp): L_spline - L_chord
!-

function dspline_len (s_chord0, s_chord1, spline, dtheta_ref) result (dlen)

implicit none

type (spline_struct) spline

real(rp) s_chord0, s_chord1, dlen
real(rp), optional :: dtheta_ref
real(rp) c(0:3), s0, ds

! x' = c(1) + 2*c2*s + 3*c3*s^2
! dlen = Integral: x'^2/2 ds

c = spline%coef
s0 = s_chord0
ds = s_chord1 - s_chord0

if (present(dtheta_ref)) then
  c(1) = c(1) - dtheta_ref
endif

dlen = (ds / 2) * ( &
        c(1)**2 + &
        (2*s0 + ds) * 2*c(1)*c(2) + &
        (3*s0*s0 + 3*s0*ds + ds*ds) * (6*c(1)*c(3) + 4*c(2)**2) / 3 + &
        (4*s0**3 + 6*s0*s0*ds + 4*s0*ds*ds + ds**3) * 3*c(2)*c(3) + &
        (5*s0**4 + 10*s0**3*ds + 10*s0*s0*ds*ds + 5*s0*ds**3 + ds**4) * 9*c(3)**2 &
       )

end function dspline_len

!----------------------------------------------------------------------------
!----------------------------------------------------------------------------
!----------------------------------------------------------------------------
!+
! Function s_ref_to_s_chord (s_ref, eleinfo) result (s_chord)
!
! Routine to calculate s_chord given s_ref.
!
! Input:
!   s_ref     -- real(rp): s-position along element ref coords.
!   eleinfo     -- csr_ele_info_struct: Element info
!
! Output:
!   s_chord   -- real(rp): s-position along centroid chord.
!-

function s_ref_to_s_chord (s_ref, eleinfo) result (s_chord)

implicit none

type (csr_ele_info_struct), target :: eleinfo
type (ele_struct), pointer :: ele

real(rp) s_ref, s_chord, dtheta, dr(3), x, g, t

!

ele => eleinfo%ele
g = ele%value(g$)

if ((ele%key == sbend$ .or. ele%key == rf_bend$) .and. abs(g) > 1d-5) then
  dtheta = eleinfo%floor0%theta - eleinfo%ref_floor0%theta
  dr = eleinfo%ref_floor0%r - eleinfo%floor0%r
  t = eleinfo%ref_floor0%theta + pi/2
  x = dr(1) * cos(t) + dr(3) * sin(t)
  s_chord = abs(ele%value(rho$)) * atan2(s_ref * cos(dtheta), abs(ele%value(rho$) + x + s_ref * sin(dtheta)))

else
  s_chord = s_ref * eleinfo%L_chord /ele%value(l$)
endif

end function s_ref_to_s_chord







!----------------------------------------------------------------------------
!----------------------------------------------------------------------------
!----------------------------------------------------------------------------
!+
! Subroutine track1_bunch_csr3d (bunch, ele, centroid, err, bunch_track)
!
! EXPERIMENTAL. NOT CURRENTLY OPERATIONAL!
!
! Routine to track a bunch of particles through an element using
! steady-state 3D CSR.
!
!
! Input:
!   bunch         -- Bunch_struct: Starting bunch position.
!   ele           -- Ele_struct: The element to track through. Must be part of a lattice.
!   centroid(0:)  -- coord_struct, Approximate beam centroid orbit for the lattice branch.
!                      Calculate this before beam tracking by tracking a single particle.
!   s_start       -- real(rp), optional: Starting position relative to ele. Default = 0
!   s_end         -- real(rp), optional: Ending position. Default is ele length.
!   bunch_track   -- bunch_track_struct, optional: Existing tracks. If bunch_track%n_pt = -1 then
!                        Overwrite any existing track.
!
! Output:
!   bunch       -- Bunch_struct: Ending bunch position.
!   err         -- Logical: Set true if there is an error. EG: Too many particles lost.
!   bunch_track -- bunch_track_struct, optional: track information if the tracking method does
!                        tracking step-by-step. When tracking through multiple elements, the 
!                        trajectory in an element is appended to the existing trajectory. 
!
!
! Notes:
!   The core routines are from the OpenCSR package developed at:
!   https://github.com/ChristopherMayes/OpenCSR
!
!-

subroutine track1_bunch_csr3d (bunch, ele, centroid, err, s_start, s_end, bunch_track)

implicit none

type (bunch_struct), target :: bunch
type (coord_struct), pointer :: c0, p
type (ele_struct), target :: ele
type (bunch_track_struct), optional :: bunch_track
type (branch_struct), pointer :: branch
type (ele_struct) :: runt
type (csr_struct), target :: csr
type (coord_struct), target :: centroid(0:)
type (coord_struct), pointer :: particle(:)

real(rp), optional :: s_start, s_end
real(rp) s0_step
real(rp) e_tot, ds_step
real(rp) Evec(3), factor, pz0
integer i, j, n, ie, ns, nb, n_step, n_live, i_step

character(*), parameter :: r_name = 'track1_bunch_csr3d'
logical err, err_flag, parallel0, parallel1

! EXPERIMENTAL. NOT CURRENTLY OPERATIONAL!

! Init

err = .true.
branch => pointer_to_branch(ele)

! This calc is only valid in SBEND elements, nonzero length
! No CSR for a zero length element.
! And taylor elements get ignored.
if (ele%value(l$) == 0 .or. ele%key /= sbend$) then
  call track1_bunch_hom (bunch, ele)
  err = .false.
  return
endif

! Set gamma, mesh size
c0 => centroid(ele%ix_ele)
call convert_pc_to((1+c0%vec(6)) * c0%p0c, c0%species, gamma = csr%mesh3d%gamma)
csr%mesh3d%nhi = space_charge_com%csr3d_mesh_size

! n_step is the number of steps to take when tracking through the element.
! csr%ds_step is the true step length.

particle => bunch%particle
! make sure that ele_len / track_step is an integer.

csr%ds_track_step = ele%value(csr_ds_step$)
if (csr%ds_track_step == 0) csr%ds_track_step = space_charge_com%ds_track_step
if (csr%ds_track_step == 0) then
  call out_io (s_fatal$, r_name, 'NEITHER SPACE_CHARGE_COM%DS_TRACK_STEP NOR CSR_TRACK_STEP FOR THIS ELEMENT ARE SET! ' // ele%name)
  if (global_com%exit_on_error) call err_exit
  return
endif

n_step = max (1, nint(ele%value(l$) / csr%ds_track_step))
csr%ds_track_step = ele%value(l$) / n_step
csr%species = bunch%particle(1)%species

if (.not. allocated(csr%position)) allocate(csr%position(size(particle)))
if (size(csr%position) < size(particle)) then
  deallocate(csr%position)
  allocate(csr%position(size(particle)))
endif

!----------------------------------------------------------------------------------------
! Loop over the tracking steps
! runt is the element that is tracked through at each step.

call save_a_bunch_step (ele, bunch, bunch_track, s_start)

do i_step = 0, n_step

  ! track through the runt

  if (i_step /= 0) then
    call element_slice_iterator (ele, branch%param, i_step, n_step, runt, s_start, s_end)
    call track1_bunch_hom (bunch, runt)
  endif
  particle => bunch%particle
  
  s0_step = i_step * csr%ds_track_step
  if (present(s_start)) s0_step = s0_step + s_start

  e_tot = ele%value(e_tot$)
  call convert_total_energy_to (e_tot, branch%param%particle, csr%gamma, beta = csr%beta)
  csr%gamma2 = csr%gamma**2

  ! Bin particles
  ! TODO: simplify this into a function, and use the function above for fft_3d
  n = 0
  do i = 1, size(particle)
    p => particle(i)
    if (p%state /= alive$) cycle
    n = n + 1
    csr%position(n)%r = p%vec(1:5:2)
    csr%position(n)%charge = p%charge
  enddo
  call deposit_particles (csr%position(1:n)%r(1), csr%position(1:n)%r(2), csr%position(1:n)%r(3), csr%mesh3d, qa=csr%position(1:n)%charge, &
    mesh_growth_factor=space_charge_com%mesh_growth_factor, mesh_shrink_factor=space_charge_com%mesh_shrink_factor)  

  ! Give particles a kick
  ! TODO: simplify with fft_3d
  print *, '---------- CSR Steady_State_3D ----------'
  
  call csr3d_steady_state_solver(csr%mesh3d%rho/product(csr%mesh3d%delta), &
              csr%mesh3d%gamma, ele%value(rho$), csr%mesh3d%delta, csr%mesh3d%efield, normalize=.false.)
  
  ! Handle first and last steps for half-kicks
  csr%kick_factor = csr%ds_track_step
  if (i_step == 0 .or. i_step == n_step) csr%kick_factor = csr%kick_factor / 2
  print *, 'kick by ds', csr%kick_factor, i_step
  
  
  print *, 'Interpolating field and kicking particles'
  do i = 1, size(particle)
    p => particle(i)
    if (p%state /= alive$) cycle
    call interpolate_field(p%vec(1), p%vec(3), p%vec(5), csr%mesh3d, E=Evec)

    factor = csr%kick_factor / (p%p0c  * p%beta) 

    pz0 = sqrt( (1.0_rp + p%vec(6))**2 - p%vec(2)**2 - p%vec(4)**2 ) ! * p0 
    p%vec(2) = p%vec(2) + Evec(1)*factor
    p%vec(4) = p%vec(4) + Evec(2)*factor
    p%vec(6) = sqrt(p%vec(2)**2 + p%vec(4)**2 + (Evec(3)*factor + pz0)**2) -1.0_rp
    ! Set beta
    call convert_pc_to (p%p0c * (1 + p%vec(6)), p%species, beta = p%beta)
  enddo

  call save_a_bunch_step (ele, bunch, bunch_track, s0_step)

enddo

err = .false.

end subroutine track1_bunch_csr3d

end module
