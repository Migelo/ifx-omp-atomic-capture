! ifx + OpenMP offload (spir64 / Intel GPU): the two `atomic capture` forms.
!
! Both kernels do the same thing: give every particle a unique 1-based
! slot inside its bin by atomically incrementing a per-bin counter (the
! counting-sort scatter in dHybridR's ParticleSort_GPU).
!
!   FORM 1  capture-old-then-update     p = c(b) ; c(b) = c(b) + 1   -> slot p+1
!   FORM 2  update-then-capture-new     c(b) = c(b) + 1 ; p = c(b)   -> slot p
!
! The semantics are identical, and both are a single fetch-and-add. On
! Intel PVC with ifx, FORM 2 is much slower than FORM 1.
!
! Usage: ./repro [npart] [nbins] [reps]     (defaults: 16777216 250000 10)

module kernels
    use iso_fortran_env, only: int32
    implicit none
contains

    subroutine zero_counters(nbins, counter)
        integer, intent(in) :: nbins
        integer(int32), intent(inout) :: counter(nbins)
        integer :: b
        !$omp target teams distribute parallel do map(tofrom: counter)
        do b = 1, nbins
            counter(b) = 0
        end do
    end subroutine zero_counters

    ! FORM 1: capture the old value, then update.
    subroutine scatter_form1(n, nbins, bin, counter, pos)
        integer, intent(in) :: n, nbins
        integer(int32), intent(in) :: bin(n)
        integer(int32), intent(inout) :: counter(nbins)
        integer(int32), intent(inout) :: pos(n)
        integer :: i, b, p
        !$omp target teams distribute parallel do private(b, p) &
        !$omp&   map(to: bin) map(tofrom: counter, pos)
        do i = 1, n
            b = bin(i)
            !$omp atomic capture
            p = counter(b)
            counter(b) = counter(b) + 1
            !$omp end atomic
            pos(i) = p + 1
        end do
    end subroutine scatter_form1

    ! FORM 2: update, then capture the new value.
    subroutine scatter_form2(n, nbins, bin, counter, pos)
        integer, intent(in) :: n, nbins
        integer(int32), intent(in) :: bin(n)
        integer(int32), intent(inout) :: counter(nbins)
        integer(int32), intent(inout) :: pos(n)
        integer :: i, b, p
        !$omp target teams distribute parallel do private(b, p) &
        !$omp&   map(to: bin) map(tofrom: counter, pos)
        do i = 1, n
            b = bin(i)
            !$omp atomic capture
            counter(b) = counter(b) + 1
            p = counter(b)
            !$omp end atomic
            pos(i) = p
        end do
    end subroutine scatter_form2

end module kernels


program repro
    use iso_fortran_env, only: int32, int64, real64
    use omp_lib
    use kernels
    implicit none

    integer :: n, nbins, reps, layout, form, r
    integer(int32), allocatable :: bin(:), counter(:), pos(:)
    real(real64), allocatable :: t(:)
    real(real64) :: t0, best(2)
    logical :: on_device, ok
    character(len=*), parameter :: layout_name(2) = [character(len=9) :: 'sorted', 'scattered']

    n = int_arg(1, 16777216)
    nbins = int_arg(2, 250000)
    reps = max(1, int_arg(3, 10))
    allocate (bin(n), counter(nbins), pos(n), t(reps))

    on_device = .false.
    !$omp target map(from: on_device)
    on_device = .not. omp_is_initial_device()
    !$omp end target

    print '(a,i0,a,i0,a,i0)', 'npart = ', n, '   nbins = ', nbins, '   reps = ', reps
    print '(a,i0,a,l1)', 'omp_get_num_devices() = ', omp_get_num_devices(), &
        '   target region ran on device: ', on_device
    if (.not. on_device) print '(a)', 'WARNING: no offload device; timings below are host fallback and meaningless'
    print '(a)', ''
    print '(a)', 'layout     form                       best [ms]   mean [ms]   check'

    do layout = 1, 2
        call make_bins(layout, n, nbins, bin)
        !$omp target data map(to: bin) map(alloc: counter, pos)
        do form = 1, 2
            do r = 0, reps                    ! r = 0 is a warm-up (JIT, page-in)
                call zero_counters(nbins, counter)
                t0 = omp_get_wtime()
                if (form == 1) then
                    call scatter_form1(n, nbins, bin, counter, pos)
                else
                    call scatter_form2(n, nbins, bin, counter, pos)
                end if
                if (r > 0) t(r) = omp_get_wtime() - t0
            end do
            !$omp target update from(counter, pos)
            ok = verify(n, nbins, bin, counter, pos)
            best(form) = minval(t)
            print '(a9,2x,a25,f10.3,2x,f10.3,3x,a)', layout_name(layout), &
                merge('1 capture-old-then-update', '2 update-then-capture-new', form == 1), &
                1.0e3_real64*best(form), 1.0e3_real64*sum(t)/reps, merge('OK  ', 'FAIL', ok)
            if (.not. ok) error stop 'verification failed'
        end do
        !$omp end target data
        print '(a9,2x,a,f0.1,a)', layout_name(layout), 'form 2 / form 1 = ', best(2)/best(1), 'x'
    end do

contains

    integer function int_arg(i, default)
        integer, intent(in) :: i, default
        character(len=32) :: s
        integer :: stat
        int_arg = default
        if (command_argument_count() >= i) then
            call get_command_argument(i, s)
            read (s, *, iostat=stat) int_arg
            if (stat /= 0) int_arg = default
        end if
    end function int_arg

    ! sorted:    consecutive particles share a bin (like a particle array that
    !            was sorted last step): neighbouring work-items hit one counter.
    ! scattered: bin = i * K mod nbins, so neighbouring work-items hit
    !            different counters.
    subroutine make_bins(layout, n, nbins, bin)
        integer, intent(in) :: layout, n, nbins
        integer(int32), intent(out) :: bin(n)
        integer :: i
        do i = 1, n
            if (layout == 1) then
                bin(i) = int(int(i - 1, int64)*nbins/n, int32) + 1
            else
                bin(i) = int(mod(int(i - 1, int64)*2654435761_int64, int(nbins, int64)), int32) + 1
            end if
        end do
    end subroutine make_bins

    ! counter(b) must equal the histogram, and the slots within each bin must
    ! be exactly a permutation of 1..count(b).
    logical function verify(n, nbins, bin, counter, pos) result(ok)
        integer, intent(in) :: n, nbins
        integer(int32), intent(in) :: bin(n), counter(nbins), pos(n)
        integer(int32), allocatable :: hist(:), off(:)
        logical, allocatable :: seen(:)
        integer :: i, b, s
        allocate (hist(nbins), off(nbins), seen(n))
        hist = 0
        do i = 1, n
            hist(bin(i)) = hist(bin(i)) + 1
        end do
        ok = all(counter == hist)
        off(1) = 0
        do b = 2, nbins
            off(b) = off(b - 1) + hist(b - 1)
        end do
        seen = .false.
        do i = 1, n
            b = bin(i)
            if (pos(i) < 1 .or. pos(i) > hist(b)) then
                ok = .false.
                return
            end if
            s = off(b) + pos(i)
            if (seen(s)) then
                ok = .false.
                return
            end if
            seen(s) = .true.
        end do
    end function verify

end program repro
